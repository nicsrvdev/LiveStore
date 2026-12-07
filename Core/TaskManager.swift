import Foundation

/// 任务类型。
public enum TaskType: String, Sendable, Codable, Hashable {
    case download
    case refresh
    case install
    case signing
    case migration
    case other
}

/// 任务阶段：字符串类型，预置值覆盖下载 / 刷新 / 安装管线的通用阶段，
/// 各模块需要更细的阶段时可直接用任意字符串构造（`TaskStage(rawValue:)`）。
public struct TaskStage: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral {

    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public static let preparing = TaskStage(rawValue: "preparing")
    public static let downloading = TaskStage(rawValue: "downloading")
    public static let signing = TaskStage(rawValue: "signing")
    public static let installing = TaskStage(rawValue: "installing")
    public static let finishing = TaskStage(rawValue: "finishing")
}

/// 任务状态机：pending → running ⇄ waiting → completed / failed / cancelled。
/// `waiting` 表示任务在等外部条件（例如等回环就绪、等用户确认），不是失败。
public enum TaskState: String, Sendable, Codable {
    case pending
    case running
    case waiting
    case completed
    case failed
    case cancelled
}

/// 任务结果：成功，或带一条可展示的失败说明。
public enum TaskResult: Sendable, Codable, Equatable {
    case success
    case failure(message: String)
}

/// 统一任务：下载、刷新、安装、签名、迁移等所有长耗时工作都以它为载体，
/// 供进度卡、刷新历史与快捷指令共享同一份状态。
public struct UnifiedTask: Identifiable, Sendable, Codable, Equatable {

    public let id: UUID
    public var type: TaskType
    public let createdAt: Date
    public var startedAt: Date?
    public var stage: TaskStage
    /// 进度 0...1；未知进度时保持 0，由 UI 按 `stage` 展示为不定进度。
    public var progress: Double
    public var status: TaskState
    /// 稳定的机器可读错误码（与 `AppError.code` 同一套取值），供诊断使用。
    public var errorCode: String?
    public var retryCount: Int
    public var result: TaskResult?

    public init(
        id: UUID = UUID(),
        type: TaskType,
        createdAt: Date = Date(),
        startedAt: Date? = nil,
        stage: TaskStage = .preparing,
        progress: Double = 0,
        status: TaskState = .pending,
        errorCode: String? = nil,
        retryCount: Int = 0,
        result: TaskResult? = nil
    ) {
        self.id = id
        self.type = type
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.stage = stage
        self.progress = progress
        self.status = status
        self.errorCode = errorCode
        self.retryCount = retryCount
        self.result = result
    }
}

/// 任务管理器协议。实现方负责状态存储与变更通知；调用方只通过协议交互。
public protocol TaskManager: Sendable {

    /// 提交一个新任务，初始状态为 `.pending`。返回创建好的任务。
    func submit(type: TaskType) async -> UnifiedTask

    /// 取消任务：运行中的任务转为 `.cancelled`；已终态的任务保持原状。
    func cancel(id: UUID) async

    /// 按 id 取任务快照，不存在时返回 nil。
    func task(id: UUID) async -> UnifiedTask?

    /// 全部任务快照，按 `createdAt` 升序。
    func allTasks() async -> [UnifiedTask]

    /// 把任务置为指定状态；进入 `.running` 时自动记录 `startedAt`。
    func setStatus(id: UUID, status: TaskState) async

    /// 更新进度与阶段（`progress` 钳制到 0...1）。
    func setProgress(id: UUID, progress: Double, stage: TaskStage) async

    /// 记录失败：状态置为 `.failed`，并写 `errorCode` 与 `result`。
    func setFailure(id: UUID, errorCode: String, message: String) async

    /// 记录成功：状态置为 `.completed`，`result` 为 `.success`。
    func setSuccess(id: UUID) async

    /// 订阅单个任务的状态变更流；任务进入终态后流自动结束。
    func observe(id: UUID) async -> AsyncStream<UnifiedTask>
}

/// 内存实现：供 Phase 1 骨架与单元测试使用。
/// 持久化（刷新历史 / 状态机恢复）由 Phase 2 的 `RefreshCenter` 在此协议之上实现，
/// 本实现不落盘、不恢复——进程退出即丢弃，调用方不得把它当作持久状态。
public actor InMemoryTaskManager: TaskManager {

    private var tasks: [UUID: UnifiedTask] = [:]
    private var continuations: [UUID: [UUID: AsyncStream<UnifiedTask>.Continuation]] = [:]

    public init() {}

    public func submit(type: TaskType) async -> UnifiedTask {
        let task = UnifiedTask(type: type)
        tasks[task.id] = task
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
        notify(task)
    }

    public func setProgress(id: UUID, progress: Double, stage: TaskStage) async {
        guard var task = tasks[id] else { return }
        task.progress = min(max(progress, 0), 1)
        task.stage = stage
        tasks[id] = task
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
}
