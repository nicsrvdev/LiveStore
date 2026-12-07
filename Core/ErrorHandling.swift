import Foundation

/// 全应用统一错误类型。
///
/// 每个 case 带一个用户可读的 `message`（`LocalizedError.errorDescription`），
/// UI 层直接展示 `message` 即可，不再各自拼文案。
/// `code` 是稳定的机器可读错误码，用于日志、刷新历史与诊断上报。
public enum AppError: Error, LocalizedError, Sendable {

    case signing(reason: String)
    case network(reason: String)
    case runtime(reason: String)
    case migration(reason: String)
    case validation(reason: String)
    case storage(reason: String)
    case unknown(reason: String)

    /// 稳定的机器可读错误码。
    public var code: String {
        switch self {
        case .signing: return "signing"
        case .network: return "network"
        case .runtime: return "runtime"
        case .migration: return "migration"
        case .validation: return "validation"
        case .storage: return "storage"
        case .unknown: return "unknown"
        }
    }

    /// 用户可读的错误说明。
    public var message: String {
        switch self {
        case .signing(let reason):
            return "签名失败：\(reason)"
        case .network(let reason):
            return "网络错误：\(reason)"
        case .runtime(let reason):
            return "运行时错误：\(reason)"
        case .migration(let reason):
            return "数据迁移失败：\(reason)"
        case .validation(let reason):
            return "数据校验失败：\(reason)"
        case .storage(let reason):
            return "存储错误：\(reason)"
        case .unknown(let reason):
            return "未知错误：\(reason)"
        }
    }

    public var errorDescription: String? { message }
}
