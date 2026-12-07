// LCDownloadStore.swift — LiveStore Phase 3 Wave 5：下载包库（vendor）。
//
// 逐字移植 base（5620f55 / bba2709）`LCDownloadStore.swift`，只做边界适配：
// - `LCPath.docPath` → 注入的 `RuntimePaths.documents`（同一位置，
//   `Documents/Downloads/`）；`FileManager` 可注入（测试用临时目录）。
// - 去掉 `ObservableObject` / `@Published`：下载库是服务层状态，UI 层
//   （Phase 7）在自己的 Store 里订阅快照，不直接观察本类。
// - `shared` 保留为便利入口（后台会话重连时 AppDelegate 用），
//   其余调用方一律经 DI 注入实例。
// 行为逐字保留：同一应用的不同版本共存；重下同一版本才替换；中断的
// 下载以未完成记录 + 边车 resume data 保留，可续传；`removeAll` 不删
// 正在传的记录（exceptingID）。
import Foundation

/// 下载库里的一条记录（完整包或中断下载）。
public struct LCDownloadedPackage: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    /// 完整包在库文件夹内的文件名。
    public var fileName: String
    public var appName: String
    public var bundleID: String?
    public var version: String?
    /// 已解出的图标 PNG（在库文件夹内），如有。
    public var iconFileName: String?
    /// 源数据里的远端图标 URL，如有。
    public var iconURL: String?
    /// 下载来源（导入的为 nil）；无 resume data 时重启下载用。
    public var sourceURL: String?
    /// 已保存包文件的字节数（完整包）。
    public var size: Int64
    public var savedAt: Date
    public var isComplete: Bool
    /// 未完成下载的进度记账。
    public var downloadedBytes: Int64
    public var totalBytes: Int64
    /// resume data 存在边车文件 `<id>.resumedata` 里。
    public var hasResumeData: Bool

    public init(
        id: String,
        fileName: String,
        appName: String,
        bundleID: String? = nil,
        version: String? = nil,
        iconFileName: String? = nil,
        iconURL: String? = nil,
        sourceURL: String? = nil,
        size: Int64 = 0,
        savedAt: Date = Date(),
        isComplete: Bool = false,
        downloadedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        hasResumeData: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.appName = appName
        self.bundleID = bundleID
        self.version = version
        self.iconFileName = iconFileName
        self.iconURL = iconURL
        self.sourceURL = sourceURL
        self.size = size
        self.savedAt = savedAt
        self.isComplete = isComplete
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.hasResumeData = hasResumeData
    }
}

/// 下载包库：源安装 / 更新 / 手动 URL 下载或文件导入的 IPA 都留在这里，
/// 而不是装完即删；同一应用的不同版本共存。
public final class LCDownloadStore: @unchecked Sendable {

    public static let shared = LCDownloadStore(paths: RuntimePaths())

    public private(set) var packages: [LCDownloadedPackage] = []

    public var folderURL: URL {
        paths.documents.appendingPathComponent("Downloads")
    }
    private var indexURL: URL {
        folderURL.appendingPathComponent("index.json")
    }

    private let paths: RuntimePaths
    private let fileManager: FileManager

    public init(paths: RuntimePaths, fileManager: FileManager = .default) {
        self.paths = paths
        self.fileManager = fileManager
        loadFromDisk()
    }

    // MARK: - Persistence

    public func loadFromDisk() {
        try? fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        var loaded: [LCDownloadedPackage] = []
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([LCDownloadedPackage].self, from: data) {
            loaded = decoded
        }
        // 丢掉包文件已不在的记录（被外部删掉）；未完成记录尚无文件，
        // 保留以便续传。
        loaded = loaded.filter { record in
            !record.isComplete || fileManager.fileExists(atPath: fileURL(for: record).path)
        }
        packages = loaded.sorted { $0.savedAt > $1.savedAt }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(packages) {
            try? data.write(to: indexURL, options: [.atomic])
        }
    }

    private func upsert(_ record: LCDownloadedPackage) {
        if let idx = packages.firstIndex(where: { $0.id == record.id }) {
            packages[idx] = record
        } else {
            packages.append(record)
        }
        packages.sort { $0.savedAt > $1.savedAt }
        persist()
    }

    // MARK: - File locations

    public func fileURL(for record: LCDownloadedPackage) -> URL {
        folderURL.appendingPathComponent(record.fileName)
    }

    public func resumeDataURL(for record: LCDownloadedPackage) -> URL {
        folderURL.appendingPathComponent("\(record.id).resumedata")
    }

    public func iconURL(for record: LCDownloadedPackage) -> URL? {
        guard let iconFileName = record.iconFileName else { return nil }
        return folderURL.appendingPathComponent(iconFileName)
    }

    /// 确定性库文件名：每个应用版本一个文件，版本共存、同一版本映射到
    /// 同一文件。应用身份未知时回落到建议名（URL / 文件名），与其他
    /// 应用的文件冲突时加后缀区分。
    private func makeFileName(bundleID: String?, version: String?, suggested: String) -> String {
        if let bundleID, !bundleID.isEmpty {
            let base = version.map { "\(bundleID)_\($0)" } ?? bundleID
            return "\(base).ipa".sanitizedStoreFileName()
        }
        var candidate = suggested.isEmpty ? "package.ipa" : suggested
        if !candidate.lowercased().hasSuffix(".ipa") && !candidate.lowercased().hasSuffix(".tipa") {
            candidate += ".ipa"
        }
        candidate = candidate.sanitizedStoreFileName()
        let stem = (candidate as NSString).deletingPathExtension
        let ext = (candidate as NSString).pathExtension
        var attempt = candidate
        var counter = 2
        while fileManager.fileExists(atPath: folderURL.appendingPathComponent(attempt).path),
              !packages.contains(where: { $0.fileName == attempt }) {
            attempt = "\(stem)-\(counter).\(ext)"
            counter += 1
        }
        return attempt
    }

    // MARK: - Records

    /// 为一次即将开始的下载建（或刷新）记录，并返回记录；下载完成后的
    /// 文件须移到该记录对应的位置。
    @discardableResult
    public func beginDownload(sourceURL: String, name: String?, bundleID: String?, version: String?, iconURL: URL?) -> LCDownloadedPackage {
        // 重下同一来源会更新其记录。
        if var existing = packages.first(where: { $0.sourceURL == sourceURL && $0.bundleID == bundleID && $0.version == version }) {
            existing.isComplete = false
            existing.downloadedBytes = 0
            existing.totalBytes = 0
            existing.hasResumeData = false
            existing.savedAt = Date()
            if let name { existing.appName = name }
            upsert(existing)
            return existing
        }
        let suggested = URL(string: sourceURL)?.lastPathComponent ?? "package.ipa"
        let record = LCDownloadedPackage(
            id: UUID().uuidString,
            fileName: makeFileName(bundleID: bundleID, version: version, suggested: suggested),
            appName: name ?? suggested,
            bundleID: bundleID,
            version: version,
            iconURL: iconURL?.absoluteString,
            sourceURL: sourceURL,
            savedAt: Date()
        )
        upsert(record)
        return record
    }

    /// 登记一个正在导入的本地文件（文件选择器 / 分享表单）：先拷进库里，
    /// 再返回记录；元数据等安装解析 IPA 后由 `updateMetadata` 补。
    @discardableResult
    public func beginImport(sourceFileURL: URL) -> LCDownloadedPackage? {
        try? fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fileName = makeFileName(bundleID: nil, version: nil, suggested: sourceFileURL.lastPathComponent)
        let destination = folderURL.appendingPathComponent(fileName)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: sourceFileURL, to: destination)
        } catch {
            return nil
        }
        let size = (try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        let record = LCDownloadedPackage(
            id: UUID().uuidString,
            fileName: fileName,
            appName: sourceFileURL.lastPathComponent,
            size: size,
            savedAt: Date(),
            isComplete: true,
            downloadedBytes: size,
            totalBytes: size
        )
        upsert(record)
        return record
    }

    /// 所有状态变更都按 id 走这里——调用方手里的快照随时会过期。
    private func mutate(_ id: String, _ change: (inout LCDownloadedPackage) -> Void) {
        guard var current = packages.first(where: { $0.id == id }) else { return }
        change(&current)
        upsert(current)
    }

    /// 标记下载完成：文件已在库位置。执行版本规则——完成包只替换
    /// 同一应用同一版本的记录，其他版本保留。
    public func markCompleted(_ record: LCDownloadedPackage) {
        if let bundleID = record.bundleID, let version = record.version {
            for other in packages where other.id != record.id && other.bundleID == bundleID && other.version == version {
                removeFiles(of: other)
                packages.removeAll { $0.id == other.id }
            }
        }
        mutate(record.id) { updated in
            updated.size = (try? fileManager.attributesOfItem(atPath: fileURL(for: updated).path)[.size] as? NSNumber)?.int64Value ?? updated.size
            updated.isComplete = true
            updated.downloadedBytes = updated.size
            updated.totalBytes = updated.size
            updated.hasResumeData = false
            updated.savedAt = Date()
        }
        if let current = packages.first(where: { $0.id == record.id }) {
            try? fileManager.removeItem(at: resumeDataURL(for: current))
        }
    }

    /// 按 id 标记完成（下载引擎按 id 跨启动追踪记录）。
    public func markCompleted(id: String) {
        guard let current = packages.first(where: { $0.id == id }) else { return }
        markCompleted(current)
    }

    public func markPartial(id: String, downloadedBytes: Int64, totalBytes: Int64, resumeData: Data?) {
        guard let current = packages.first(where: { $0.id == id }) else { return }
        markPartial(current, downloadedBytes: downloadedBytes, totalBytes: totalBytes, resumeData: resumeData)
    }

    /// 运行中下载的纯进度刷新（不改其他字段，不动 savedAt）。
    public func updateProgress(id: String, downloadedBytes: Int64, totalBytes: Int64) {
        mutate(id) { updated in
            updated.downloadedBytes = downloadedBytes
            if totalBytes > 0 {
                updated.totalBytes = totalBytes
            }
        }
    }

    /// 标记下载中断，保留进度与系统给的 resume data，下载页可继续传。
    public func markPartial(_ record: LCDownloadedPackage, downloadedBytes: Int64, totalBytes: Int64, resumeData: Data?) {
        if let resumeData {
            try? resumeData.write(to: resumeDataURL(for: record), options: [.atomic])
        }
        mutate(record.id) { updated in
            updated.isComplete = false
            updated.downloadedBytes = downloadedBytes
            updated.totalBytes = totalBytes
            if resumeData != nil {
                updated.hasResumeData = true
            }
        }
    }

    /// 安装解析 IPA 后补应用身份，并执行同一版本替换规则（导入的版本
    /// 若已在库里，替换那份拷贝）。
    public func updateMetadata(_ record: LCDownloadedPackage, appName: String, bundleID: String, version: String?) {
        if let version {
            for other in packages where other.id != record.id && other.bundleID == bundleID && other.version == version && other.isComplete {
                removeFiles(of: other)
                packages.removeAll { $0.id == other.id }
            }
        }
        mutate(record.id) { updated in
            updated.appName = appName
            updated.bundleID = bundleID
            updated.version = version
        }
    }

    /// 把解出的应用图标拷进库里，应用卸载后行里仍有图标。
    public func attachIcon(_ record: LCDownloadedPackage, fromIconFile source: URL) {
        let iconName = "\(record.id)-icon.png"
        let destination = folderURL.appendingPathComponent(iconName)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.copyItem(at: source, to: destination)
            mutate(record.id) { updated in
                updated.iconFileName = iconName
            }
        } catch {
            // 图标只是装饰，绝不因此让流程失败。
        }
    }

    // MARK: - Removal

    private func removeFiles(of record: LCDownloadedPackage) {
        try? fileManager.removeItem(at: fileURL(for: record))
        try? fileManager.removeItem(at: resumeDataURL(for: record))
        if let icon = iconURL(for: record) {
            try? fileManager.removeItem(at: icon)
        }
    }

    public func remove(_ record: LCDownloadedPackage) {
        removeFiles(of: record)
        packages.removeAll { $0.id == record.id }
        persist()
    }

    /// 清空全部，但正在传的记录除外（那条记录在传输中途，删记录与
    /// 未完成文件会损坏任务）。
    public func removeAll(exceptingID: String? = nil) {
        for record in packages where record.id != exceptingID {
            removeFiles(of: record)
        }
        packages.removeAll { $0.id != exceptingID }
        persist()
    }

    // MARK: - Totals

    public var totalSize: Int64 {
        packages.filter { $0.isComplete }.reduce(0) { $0 + $1.size }
    }

    public var count: Int {
        packages.count
    }
}

private extension String {
    /// 库文件名的安全形式：路径分隔符与其他危险字符变下划线。
    func sanitizedStoreFileName() -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return components(separatedBy: bad).joined(separator: "_")
    }
}
