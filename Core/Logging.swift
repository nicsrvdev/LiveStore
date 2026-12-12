import Foundation
import os

/// 统一日志：`os.log` 的薄包装，并同步落盘文件
/// （`LogFileStore`，P8-069）——错误日志页与导出读文件，
/// 跨进程/跨重启可读；os_log 保留供系统控制台。
///
/// 格式统一为 `[子系统] [级别] 消息`，例如 `[database] [error] 无法打开数据库`。
/// 子系统即分类枚举 `LogCategory`，与 `os.Logger` 的 category 一一对应。
///
/// 记录侧规则（P8-023）：
/// - 最低级别过滤：低于 `LogConfiguration.minimumLevel` 的条目
///   不落盘（不进 os_log）；默认 `.info`，即 debug 默认不进
///   错误日志页。级别来源可注入（见 `LogConfiguration`），
///   设置 UI 只需写 `UnifiedLogger.minimumLevelDefaultsKey`
///   对应的 UserDefaults 键（值为 `LogLevel.rawValue`）。
/// - 落盘下限：os_log 的 debug / info 只进内存、不持久化，
///   `OSLogStore` 读不到——最低级别选到调试也看不到 info
///   条目（P8-022 客人签名结构自检 info 条目真机缺失即此因，
///   记录侧过滤与现读均无误）。故出口把 debug / info 以
///   notice 型落盘，真实级别保留在消息 `[级别]` 前缀里，
///   日志页解析优先取前缀，筛选语义不变。
/// - 去重限频：`.warning` 及以上同分类 / 同级别 / 同文案在
///   去重窗口（默认 60 s）内只记第一条，其余计数合并，窗口
///   过后再次出现时在文案后附合并条数。info 以下不去重。
/// - 脱敏：所有文案落盘前经 `LogRedaction` 处理。
///
/// 安全规则：禁止记录任何敏感凭据——Apple ID 密码、证书密码、P12 内容、
/// Anisette token、配对文件内容、Keychain 条目值一律不得经过本日志。
/// 需要记录诊断信息时只记布尔值 / 长度 / 哈希摘要 / 错误码。
/// 弹窗错误走 `error(_:context:category:)` /
/// `error(presentedMessage:context:category:)`，只记错误域 / 码 /
/// 原因，原因中的邮箱（Apple ID 全文）、token、密码赋值会被脱敏。
public struct UnifiedLogger: Sendable {

    /// 最低级别的 UserDefaults 键（设置 UI 写 `LogLevel.rawValue`，
    /// 记录侧每次落盘现读，改完即时生效、无需重启）。
    public static let minimumLevelDefaultsKey = "logMinimumLevel"

    public static let shared = UnifiedLogger()

    private let configuration: LogConfiguration
    private let sink: @Sendable (LogEntry) -> Void
    private let dedupe = LogDedupeState()

    /// - Parameters:
    ///   - configuration: 最低级别来源 / 去重窗口 / 时钟（可注入，
    ///     默认读 UserDefaults 键、缺省 `.info`）。
    ///   - sink: 条目出口（可注入供测试捕获）；nil 时写 os_log。
    public init(
        configuration: LogConfiguration = .userDefaults(),
        sink: (@Sendable (LogEntry) -> Void)? = nil
    ) {
        self.configuration = configuration
        if let sink {
            self.sink = sink
        } else {
            var built: [LogCategory: Logger] = [:]
            for category in LogCategory.allCases {
                built[category] = Logger(
                    subsystem: "com.livestore.app",
                    category: category.rawValue
                )
            }
            let loggers = built
            self.sink = { entry in
                // 文件落盘（P8-069）：os_log 只能经 OSLogStore
                // 读本进程，intent/后台进程日志读不到。
                LogFileStore.append(entry)
                guard let logger = loggers[entry.category] else { return }
                let formatted = entry.message
                switch Self.persistedLevel(for: entry.level) {
                case .debug, .info, .notice:
                    logger.notice("\(formatted, privacy: .public)")
                case .warning:
                    logger.warning("\(formatted, privacy: .public)")
                case .error:
                    logger.error("\(formatted, privacy: .public)")
                case .fault:
                    logger.fault("\(formatted, privacy: .public)")
                }
            }
        }
    }

    /// 条目实际写入 os_log 的类型级别：debug / info 抬到
    /// notice 落盘（见文件头「落盘下限」），其余原样。真实
    /// 级别在消息前缀中，读取侧以此为准。
    static func persistedLevel(for level: LogLevel) -> LogLevel {
        level < .notice ? .notice : level
    }

    public func log(_ message: String, category: LogCategory, level: LogLevel = .info) {
        // 分级过滤：低于最低级别不落盘。
        guard level >= configuration.minimumLevel() else { return }
        let redacted = LogRedaction.redact(message)
        var suffix = ""
        if level >= .warning, configuration.dedupeWindow > 0 {
            let key = "\(category.rawValue)|\(level.rawValue)|\(redacted)"
            guard let merged = dedupe.admit(
                key: key,
                now: configuration.now(),
                window: configuration.dedupeWindow
            ) else {
                // 窗口内重复：抑制并计数，待下次放行时合并报告。
                return
            }
            if merged > 0 {
                suffix = " (+\(merged) duplicates suppressed)"
            }
        }
        sink(LogEntry(
            message: "[\(category.rawValue)] [\(level.rawValue)] \(redacted)\(suffix)",
            category: category,
            level: level,
            date: configuration.now()
        ))
    }

    public func debug(_ message: String, category: LogCategory) {
        log(message, category: category, level: .debug)
    }

    public func info(_ message: String, category: LogCategory) {
        log(message, category: category, level: .info)
    }

    public func notice(_ message: String, category: LogCategory) {
        log(message, category: category, level: .notice)
    }

    public func warning(_ message: String, category: LogCategory) {
        log(message, category: category, level: .warning)
    }

    public func error(_ message: String, category: LogCategory) {
        log(message, category: category, level: .error)
    }

    public func fault(_ message: String, category: LogCategory) {
        log(message, category: category, level: .fault)
    }

    // MARK: - 错误出口（弹窗错误必须同时记日志，P8-023）

    /// 记录一个将要弹窗 / 已作为失败结果呈现的错误：上下文 +
    /// 错误域 / 码 + 原因。`AppError` 记其稳定机器码，其余记
    /// `NSError` 的 domain / code。原因经脱敏与截断，绝不记
    /// 密码 / token / Apple ID 全文。
    public func error(
        _ error: Error,
        context: String,
        category: LogCategory
    ) {
        log(
            "\(context): \(Self.describe(error))",
            category: category,
            level: .error
        )
    }

    /// 记录一个只有文案的弹窗错误（ObjC 启动核心 `appError`、
    /// 校验文案等无 `Error` 对象的出口）：上下文 + 文案（脱敏）。
    public func error(
        presentedMessage: String,
        context: String,
        category: LogCategory
    ) {
        log(
            "\(context): \(presentedMessage)",
            category: category,
            level: .error
        )
    }

    /// 同 `error(presentedMessage:...)`，但按 warning 记录
    /// （用户可预期 / 可恢复的呈现，如验证取消、自动探针失败）。
    public func warning(
        presentedMessage: String,
        context: String,
        category: LogCategory
    ) {
        log(
            "\(context): \(presentedMessage)",
            category: category,
            level: .warning
        )
    }

    /// 错误的域 / 码 / 原因拼装（脱敏在 `log` 内统一做，
    /// 这里只截断防超长原因刷屏）。
    static func describe(_ error: Error) -> String {
        let reason: String
        let tag: String
        if let appError = error as? AppError {
            tag = "AppError/\(appError.code)"
            reason = appError.message
        } else {
            let nsError = error as NSError
            tag = "\(nsError.domain) \(nsError.code)"
            reason = error.localizedDescription
        }
        let truncated = reason.count > 1000
            ? String(reason.prefix(1000)) + "..."
            : reason
        return "[\(tag)] \(truncated)"
    }
}

/// 一条已放行（过分级与去重）的日志条目，`message` 为含
/// `[分类] [级别]` 前缀的完整文案（与错误日志页所见一致）。
public struct LogEntry: Sendable, Equatable {
    public var message: String
    public var category: LogCategory
    public var level: LogLevel
    /// 记录时刻（文件落盘用，P8-069）。
    public var date: Date

    public init(
        message: String, category: LogCategory, level: LogLevel,
        date: Date = Date()
    ) {
        self.message = message
        self.category = category
        self.level = level
        self.date = date
    }
}

/// 日志记录配置：最低级别来源、去重窗口与时钟均可注入。
/// 设置 UI（P8-023 E2）接线方式：写 UserDefaults 键
/// `UnifiedLogger.minimumLevelDefaultsKey` = `LogLevel.rawValue`
/// （debug / info / notice / warning / error / fault），
/// 缺省或非法值回落 `.info`。
public struct LogConfiguration: Sendable {

    /// 最低记录级别的来源（每次落盘现读）。
    public var minimumLevel: @Sendable () -> LogLevel
    /// warning 及以上相同文案的去重窗口（秒）；<= 0 关闭去重。
    public var dedupeWindow: TimeInterval
    /// 时钟（测试注入）。
    public var now: @Sendable () -> Date

    public init(
        minimumLevel: @escaping @Sendable () -> LogLevel = { .info },
        dedupeWindow: TimeInterval = 60,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.minimumLevel = minimumLevel
        self.dedupeWindow = dedupeWindow
        self.now = now
    }

    /// 固定最低级别（测试 / 特殊实例）。
    public static func fixed(
        _ level: LogLevel,
        dedupeWindow: TimeInterval = 60,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> LogConfiguration {
        LogConfiguration(
            minimumLevel: { level },
            dedupeWindow: dedupeWindow,
            now: now
        )
    }

    /// 从 UserDefaults 读最低级别（生产默认来源）。
    public static func userDefaults(
        _ defaults: UserDefaults = .standard,
        key: String = UnifiedLogger.minimumLevelDefaultsKey,
        dedupeWindow: TimeInterval = 60
    ) -> LogConfiguration {
        LogConfiguration(
            minimumLevel: {
                defaults.string(forKey: key)
                    .flatMap(LogLevel.init(rawValue:)) ?? .info
            },
            dedupeWindow: dedupeWindow
        )
    }
}

/// 去重状态（锁保护；`UnifiedLogger` 值拷贝共享同一状态，
/// 故 `shared` 的各引用方共用一份去重表）。
private final class LogDedupeState: @unchecked Sendable {

    private let lock = NSLock()
    /// key -> (上次放行时刻, 窗口内被抑制条数)。
    private var records: [String: (lastEmitted: Date, suppressed: Int)] = [:]

    /// 是否放行本次条目：放行时返回此前被抑制的条数
    /// （供合并报告），抑制时返回 nil。
    func admit(key: String, now: Date, window: TimeInterval) -> Int? {
        lock.withLock { () -> Int? in
            if let record = records[key],
               now.timeIntervalSince(record.lastEmitted) < window {
                records[key] = (record.lastEmitted, record.suppressed + 1)
                return nil
            }
            let merged = records[key]?.suppressed ?? 0
            records[key] = (now, 0)
            // 防无界增长：表过大时清掉窗口外旧记录。
            if records.count > 512 {
                records = records.filter {
                    now.timeIntervalSince($0.value.lastEmitted) < window
                }
            }
            return merged
        }
    }
}

/// 落盘前脱敏：邮箱（Apple ID 全文）、Bearer token、
/// password / token / secret 等赋值、超长 token 串一律替换。
/// 只做文案级兜底，不替代调用方「不传凭据」的纪律。
public enum LogRedaction {

    // NSRegularExpression 不可变且线程安全，静态共享。
    private nonisolated(unsafe) static let patterns: [(regex: NSRegularExpression, replacement: String)] = {
        let specs: [(String, String)] = [
            // 邮箱 / Apple ID 全文。
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
             "<redacted-email>"),
            // Authorization: Bearer xxx。
            (#"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+"#,
             "Bearer <redacted>"),
            // password= / token: / secret= 等赋值（含 URL query）。
            (#"(?i)\b(password|passwd|pwd|token|secret|api[_-]?key|access[_-]?key)\b(\s*[:=]\s*)[^\s&,;]+"#,
             "$1$2<redacted>"),
            // 超长 token 串（hex / base64url 形态，>= 40 字符）。
            (#"\b[A-Za-z0-9_-]{40,}\b"#,
             "<redacted>"),
        ]
        return specs.compactMap { pattern, replacement in
            (try? NSRegularExpression(pattern: pattern)).map {
                (regex: $0, replacement: replacement)
            }
        }
    }()

    public static func redact(_ text: String) -> String {
        var result = text
        for (regex, replacement) in patterns {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: replacement
            )
        }
        return result
    }
}

/// 日志分类（子系统）。新增模块时先在这里加分类，再使用。
public enum LogCategory: String, Sendable, CaseIterable {
    case app
    case core
    case database
    case network
    case signing
    case refresh
    case runtime
    case automation
    case migration
    case ui
}

/// 日志级别，与 `os_log_type_t` 对应；`Comparable` 按严重度排序，
/// 供最低级别过滤比较。rawValue 即设置 UI 写入 UserDefaults 的值。
public enum LogLevel: String, Sendable, CaseIterable, Comparable {
    case debug
    case info
    case notice
    case warning
    case error
    case fault

    /// 严重度序数（越大越严重）。
    public var severity: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .notice: return 2
        case .warning: return 3
        case .error: return 4
        case .fault: return 5
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.severity < rhs.severity
    }
}
