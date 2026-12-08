import Foundation
import os

/// 统一日志：`os.log` 的薄包装。
///
/// 格式统一为 `[子系统] [级别] 消息`，例如 `[database] [error] 无法打开数据库`。
/// 子系统即分类枚举 `LogCategory`，与 `os.Logger` 的 category 一一对应。
///
/// 安全规则：禁止记录任何敏感凭据——Apple ID 密码、证书密码、P12 内容、
/// Anisette token、配对文件内容、Keychain 条目值一律不得经过本日志。
/// 需要记录诊断信息时只记布尔值 / 长度 / 哈希摘要 / 错误码。
public struct UnifiedLogger: Sendable {

    public static let shared = UnifiedLogger()

    private let loggers: [LogCategory: Logger]

    public init() {
        var built: [LogCategory: Logger] = [:]
        for category in LogCategory.allCases {
            built[category] = Logger(
                subsystem: "com.livestore.app",
                category: category.rawValue
            )
        }
        self.loggers = built
    }

    public func log(_ message: String, category: LogCategory, level: LogLevel = .info) {
        guard let logger = loggers[category] else { return }
        let formatted = "[\(category.rawValue)] [\(level.rawValue)] \(message)"
        switch level {
        case .debug:
            logger.debug("\(formatted, privacy: .public)")
        case .info:
            logger.info("\(formatted, privacy: .public)")
        case .notice:
            logger.notice("\(formatted, privacy: .public)")
        case .warning:
            logger.warning("\(formatted, privacy: .public)")
        case .error:
            logger.error("\(formatted, privacy: .public)")
        case .fault:
            logger.fault("\(formatted, privacy: .public)")
        }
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

/// 日志级别，与 `os_log_type_t` 对应。
public enum LogLevel: String, Sendable {
    case debug
    case info
    case notice
    case warning
    case error
    case fault
}
