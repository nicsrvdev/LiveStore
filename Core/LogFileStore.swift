import Foundation

/// 文件日志存储（P8-069）：统一日志除 os_log 外同步落盘到
/// App Group 容器，错误日志页与导出从文件读。
///
/// 背景：原实现只写 os_log，设置页经
/// `OSLogStore(scope: .currentProcessIdentifier)` 读取——只能读
/// 本进程条目。快捷指令/后台续签在另一进程（或 App 已重启）
/// 产生的失败日志全部读不到，2026-12-12 真机导出为 0 条。
/// 文件落盘后跨进程、跨重启可读，锁屏 intent 进程同样可写。
///
/// 格式：一行一条 `ISO8601时间\t分类\t[分类] [级别] 消息`，
/// 消息内换行/制表符转义。目录与文件用
/// completeUntilFirstUserAuthentication 保护，首次解锁后
/// 锁屏可写（与账号会话/证书 Keychain 可达性同口径，P8-064）。
/// 上限约 2 MB，超限保留后半（按行边界截断）。
public enum LogFileStore {

    /// 单条文件日志（读取侧结构化形态）。
    public struct StoredEntry: Sendable, Equatable {
        public var date: Date
        public var category: String
        /// 含 `[分类] [级别]` 前缀的完整文案。
        public var message: String
        public init(date: Date, category: String, message: String) {
            self.date = date
            self.category = category
            self.message = message
        }
    }

    static let maxBytes = 2_000_000
    static let keepBytes = 1_000_000

    private static let queue = DispatchQueue(
        label: "com.livestore.app.log-file-store"
    )

    /// 日志文件 URL（App Group 容器 `Logs/livestore.log`；
    /// Group 不可用时回落 Application Support，不静默丢日志）。
    public static var fileURL: URL {
        if let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier:
                Configuration.appGroupIdentifier
        ) {
            return group
                .appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent("livestore.log")
        }
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("livestore.log")
    }

    /// 追加一条（串行队列 + O_APPEND 单次写，跨进程不交错
    /// 截断；失败静默——日志本身不能拖垮业务路径）。
    public static func append(_ entry: LogEntry) {
        append(entry, to: fileURL)
    }

    static func append(_ entry: LogEntry, to url: URL) {
        let line = encode(entry)
        queue.async {
            ensureDirectory(for: url)
            rotateIfNeeded(url)
            let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            let bytes = Array(line.utf8)
            _ = bytes.withUnsafeBufferPointer { buffer in
                write(fd, buffer.baseAddress, buffer.count)
            }
        }
    }

    /// 同步等待队列排空（导出/测试前用，保证刚写的条目可读）。
    public static func flush() {
        queue.sync {}
    }

    /// 读窗口内条目（时间正序，最新在后；上限取最新 limit 条）。
    public static func readEntries(
        windowHours: Int, limit: Int, now: Date = Date()
    ) -> [StoredEntry] {
        readEntries(from: fileURL, windowHours: windowHours,
                    limit: limit, now: now)
    }

    static func readEntries(
        from url: URL, windowHours: Int, limit: Int, now: Date
    ) -> [StoredEntry] {
        flush()
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else { return [] }
        let cutoff = now.addingTimeInterval(
            -TimeInterval(windowHours) * 3600
        )
        var entries: [StoredEntry] = []
        for rawLine in text.split(separator: "\n") {
            guard let entry = decode(String(rawLine)),
                  entry.date >= cutoff
            else { continue }
            entries.append(entry)
        }
        if entries.count > limit {
            entries = Array(entries.suffix(limit))
        }
        return entries
    }

    // MARK: - 编解码（纯函数，可单测）

    static func encode(_ entry: LogEntry) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime,
                                   .withFractionalSeconds]
        let message = entry.message
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\(formatter.string(from: entry.date))"
            + "\t\(entry.category.rawValue)\t\(message)\n"
    }

    static func decode(_ line: String) -> StoredEntry? {
        let parts = line.split(
            separator: "\t", maxSplits: 2,
            omittingEmptySubsequences: false
        )
        guard parts.count == 3 else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime,
                                   .withFractionalSeconds]
        guard let date = formatter.date(from: String(parts[0]))
        else { return nil }
        // 左到右扫描还原转义，避免 \\t 被误读为制表符。
        var message = ""
        var iterator = String(parts[2]).makeIterator()
        while let char = iterator.next() {
            guard char == "\\", let escaped = iterator.next() else {
                message.append(char)
                continue
            }
            switch escaped {
            case "n": message.append("\n")
            case "t": message.append("\t")
            default: message.append(escaped)
            }
        }
        return StoredEntry(
            date: date, category: String(parts[1]), message: message
        )
    }

    // MARK: - 目录与轮转

    private static func ensureDirectory(for url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [
                .protectionKey:
                    FileProtectionType.completeUntilFirstUserAuthentication,
            ]
        )
    }

    private static func rotateIfNeeded(_ url: URL) {
        guard let attributes = try? FileManager.default
                .attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int,
              size > maxBytes,
              let data = try? Data(contentsOf: url)
        else { return }
        var tail = data.suffix(keepBytes)
        if let newline = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = tail[tail.index(after: newline)...]
        }
        try? tail.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.protectionKey:
                FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }
}
