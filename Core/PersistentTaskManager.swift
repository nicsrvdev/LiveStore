// PersistentTaskManager.swift — LiveStore Phase 2 Wave 4
//
// 持久化任务管理器：与 `InMemoryTaskManager` 同一协议（`TaskManager`），
// 任务以 JSON 落盘（每个任务一个文件），进程重启后可恢复。
// 对调用方而言，除持久化外行为与内存实现一致，可直接替换 DI 中的内存实现。
// 存储位置：App Group 容器内 `Tasks/` 目录（`Configuration.appGroupIdentifier`）。
// 写操作先写临时文件再移动（原子写）；初始化时加载全部任务，
// 并清理 7 天前已完成的任务。
// 注意：协议方法不抛错，落盘失败只记日志，不改变内存中的任务状态——
// 调用方仍能拿到一致的内存快照，持久化失败不伪装成任务失败。

import Foundation

/// 持久化任务管理器。
public actor PersistentTaskManager: TaskManager {

    /// 已完成任务的保留期限：超过该期限的已完成任务在初始化时清理。
    public static let completedTaskRetention: TimeInterval = 7 * 24 * 60 * 60

    private var tasks: [UUID: UnifiedTask] = [:]
    private var continuations: [UUID: [UUID: AsyncStream<UnifiedTask>.Continuation]] = [:]
    private let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    /// 指定目录初始化（单元测试注入临时目录用）。
    ///
    /// 初始化时创建目录（若不存在）、加载目录内全部任务文件，
    /// 并清理 7 天前已完成的任务。
    public init(directory: URL) {
        self.directory = directory
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        loadAll()
        pruneCompletedTasks()
    }

    /// 默认初始化：App Group 容器内 `Tasks/` 目录。
    ///
    /// - Throws: App Group 容器不可用时抛出 `AppError.storage`，
    ///   不静默回落到沙盒私目录（与 `DatabaseStack` 同款策略）。
    public convenience init() throws {
        guard let groupURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
        ) else {
            throw AppError.storage(reason: LocalizedText.string("core.error.appGroupUnavailable", Configuration.appGroupIdentifier))
        }
        self.init(directory: groupURL.appendingPathComponent("Tasks", isDirectory: true))
    }

    public func submit(type: TaskType) async -> UnifiedTask {
        let task = UnifiedTask(type: type)
        tasks[task.id] = task
        persist(task)
        return task
    }

    public func cancel(id: UUID) async {
        guard var task = tasks[id] else { return }
        switch task.status {
        case .completed, .failed, .cancelled:
            return
        case .pending, .running, .waiting:
            task.status = .cancelled
            tasks[id] = task
            persist(task)
            notify(task)
        }
    }

    public func task(id: UUID) async -> UnifiedTask? {
        tasks[id]
    }

    public func allTasks() async -> [UnifiedTask] {
        tasks.values.sorted { $0.createdAt < $1.createdAt }
    }

    public func setStatus(id: UUID, status: TaskState) async {
        guard var task = tasks[id] else { return }
        if task.status == .completed || task.status == .failed || task.status == .cancelled {
            return
        }
        task.status = status
        if status == .running && task.startedAt == nil {
            task.startedAt = Date()
        }
        tasks[id] = task
        persist(task)
        notify(task)
    }

    public func setProgress(id: UUID, progress: Double, stage: TaskStage) async {
        guard var task = tasks[id] else { return }
        task.progress = min(max(progress, 0), 1)
        task.stage = stage
        tasks[id] = task
        persist(task)
        notify(task)
    }

    public func setFailure(id: UUID, errorCode: String, message: String) async {
        guard var task = tasks[id] else { return }
        if task.status == .completed || task.status == .failed || task.status == .cancelled {
            return
        }
        task.status = .failed
        task.errorCode = errorCode
        task.result = .failure(message: message)
        tasks[id] = task
        persist(task)
        notify(task)
    }

    public func setSuccess(id: UUID) async {
        guard var task = tasks[id] else { return }
        if task.status == .completed || task.status == .failed || task.status == .cancelled {
            return
        }
        task.status = .completed
        task.result = .success
        tasks[id] = task
        persist(task)
        notify(task)
    }

    public func observe(id: UUID) async -> AsyncStream<UnifiedTask> {
        AsyncStream { continuation in
            let subscriptionID = UUID()
            Task { await self.addContinuation(id: id, subscriptionID: subscriptionID, continuation: continuation) }
            continuation.onTermination = { _ in
                Task { await self.removeContinuation(id: id, subscriptionID: subscriptionID) }
            }
        }
    }

    private func addContinuation(
        id: UUID,
        subscriptionID: UUID,
        continuation: AsyncStream<UnifiedTask>.Continuation
    ) {
        continuations[id, default: [:]][subscriptionID] = continuation
        if let task = tasks[id] {
            continuation.yield(task)
        }
    }

    private func removeContinuation(id: UUID, subscriptionID: UUID) {
        continuations[id]?.removeValue(forKey: subscriptionID)?.finish()
        if continuations[id]?.isEmpty == true {
            continuations.removeValue(forKey: id)
        }
    }

    private func notify(_ task: UnifiedTask) {
        guard let subscribers = continuations[task.id] else { return }
        for continuation in subscribers.values {
            continuation.yield(task)
        }
        if task.status == .completed || task.status == .failed || task.status == .cancelled {
            for continuation in subscribers.values {
                continuation.finish()
            }
            continuations.removeValue(forKey: task.id)
        }
    }

    // MARK: - 持久化

    /// 任务文件：`<uuid>.json`。
    private func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    /// 原子写：先把 JSON 写到同目录的临时文件，再移动到位（覆盖旧文件）。
    /// 移动前若目标已存在先删除；任何一步失败只记日志，不抛错。
    private func persist(_ task: UnifiedTask) {
        do {
            let data = try encoder.encode(task)
            let destination = fileURL(for: task.id)
            let temporary = destination.appendingPathExtension("tmp")
            try data.write(to: temporary)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            UnifiedLogger.shared.error("任务落盘失败 \(task.id.uuidString)：\(error.localizedDescription)", category: .core)
        }
    }

    /// 加载目录内全部任务文件；损坏的文件跳过并记日志，不阻塞其它任务恢复。
    /// 崩溃遗留的临时文件（`.tmp`）一并清理。
    private func loadAll() {
        guard let fileURLs = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }
        for fileURL in fileURLs {
            if fileURL.pathExtension == "tmp" {
                try? FileManager.default.removeItem(at: fileURL)
                continue
            }
            guard fileURL.pathExtension == "json" else { continue }
            guard let data = try? Data(contentsOf: fileURL),
                  let task = try? decoder.decode(UnifiedTask.self, from: data) else {
                UnifiedLogger.shared.warning("任务文件无法解析，已跳过：\(fileURL.lastPathComponent)", category: .core)
                continue
            }
            tasks[task.id] = task
        }
    }

    /// 清理 7 天前已完成的任务（内存与文件一并删除）。
    private func pruneCompletedTasks() {
        let cutoff = Date().addingTimeInterval(-Self.completedTaskRetention)
        for task in tasks.values where task.status == .completed && task.createdAt < cutoff {
            tasks.removeValue(forKey: task.id)
            try? FileManager.default.removeItem(at: fileURL(for: task.id))
        }
    }
}
