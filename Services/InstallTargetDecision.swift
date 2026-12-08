// InstallTargetDecision.swift — LiveStore Phase 7 Wave 3（D-11）
//
// 安装目标判定助手 + 待安装请求队列。文件导入 / 链接导入 / 深链
// 导入（本波）与源内安装（Wave 4）共用同一套判断：
//
// - 设置「安装时询问目标」关 → 直达容器（.guest），不弹选择；
// - 开且活动侧载应用 < 3 → 弹选择（侧载 / 装进容器）；
// - 开且活动侧载应用 ≥ 3 → 直达容器（免费账号侧载名额已满，
//   不再让用户选一个注定失败的侧载）。
//
// 判定本身是纯函数（`InstallTargetPolicy.decide`），可单测钉死
// 矩阵；`InstallTargetResolver` 负责读 Configuration 开关与
// 数据库活动侧载计数。计数读不到（数据库不可用 / 查询失败）时
// 按「需要选择」处理——让用户显式决定，绝不静默侧载或静默
// 装进容器冒充用户选择。
//
// 深链（install?url= / .ipa 文件）到达时没有 UI 上下文：判定为
// 需要选择时把请求暂存进 `PendingInstallCenter`，前台由根视图
// 呈现选择 sheet；用户取消即放弃，不安装。判定为直达容器时
// 深链直接安装，不进队列。

import Combine
import Foundation

/// 一次安装目标判定结果。
public enum InstallTargetDecision: Sendable, Equatable {
    /// 不弹选择，直接按该目标安装。
    case direct(InstallationTarget)
    /// 需要用户在选择 sheet 里决定侧载还是装进容器。
    case needsChoice
}

/// D-11 判定纯函数。
public enum InstallTargetPolicy {

    /// 活动侧载应用达到此数后不再弹选择、直达容器。
    public static let sideloadedPromptLimit = 3

    /// - Parameters:
    ///   - promptEnabled: 设置「安装时询问目标」是否开启。
    ///   - activeSideloadedCount: 当前活动侧载应用数；nil 表示
    ///     计数未知（数据库不可用等），开启询问时按需要选择处理。
    public static func decide(
        promptEnabled: Bool,
        activeSideloadedCount: Int?
    ) -> InstallTargetDecision {
        guard promptEnabled else { return .direct(.guest) }
        guard let activeSideloadedCount else { return .needsChoice }
        return activeSideloadedCount < sideloadedPromptLimit
            ? .needsChoice
            : .direct(.guest)
    }
}

/// 判定解析器：读开关 + 活动侧载计数，产出判定结果。
///
/// UI 入口（文件 / 链接）与深链共用；Wave 4 源内安装接同一
/// 解析器，不另写判断。`database` 为 nil 或计数查询失败时
/// 计数按未知处理（见 `InstallTargetPolicy`）。
public struct InstallTargetResolver: Sendable {

    private let configuration: Configuration
    private let database: DatabaseStack?

    public init(configuration: Configuration, database: DatabaseStack?) {
        self.configuration = configuration
        self.database = database
    }

    /// 当前判定。询问开关关时不查数据库，直接直达容器。
    public func decision() async -> InstallTargetDecision {
        guard configuration.promptInstallTarget else {
            return .direct(.guest)
        }
        var count: Int?
        if let database {
            count = try? await database.activeSideloadedApps().count
        }
        return InstallTargetPolicy.decide(
            promptEnabled: true,
            activeSideloadedCount: count
        )
    }
}

/// 一条暂存待用户选择目标的安装请求（深链无 UI 上下文时入队）。
public struct PendingInstallRequest: Sendable, Equatable, Identifiable {
    public var id: UUID
    /// 安装来源（本地 .ipa 文件或 http(s) 链接）。
    public var sourceURL: URL
    /// 入队时间（队列按入队顺序逐个呈现）。
    public var enqueuedAt: Date

    public init(id: UUID = UUID(), sourceURL: URL, enqueuedAt: Date = Date()) {
        self.id = id
        self.sourceURL = sourceURL
        self.enqueuedAt = enqueuedAt
    }
}

/// 待安装请求队列：深链判定为需要选择时暂存，前台根视图按
/// 队列顺序呈现选择 sheet，用户选定或取消后出队、呈现下一条。
///
/// 只管队列状态，不执行安装——安装由呈现方（根视图）经安装
/// 服务执行，与文件 / 链接入口同一条管线。
@MainActor
public final class PendingInstallCenter: ObservableObject {

    /// 全部待处理请求（入队顺序）。
    @Published public private(set) var pending: [PendingInstallRequest] = []

    public init() {}

    /// 当前应呈现选择 sheet 的请求（队首）；无待处理时为 nil。
    public var presented: PendingInstallRequest? { pending.first }

    /// 入队一条待安装请求。同一来源重复入队（深链连发）只保留
    /// 一条，避免连弹两次选择。
    @discardableResult
    public func enqueue(sourceURL: URL) -> PendingInstallRequest {
        if let existing = pending.first(where: { $0.sourceURL == sourceURL }) {
            return existing
        }
        let request = PendingInstallRequest(sourceURL: sourceURL)
        pending.append(request)
        return request
    }

    /// 用户已选定目标（或取消）：该请求出队，下一条自动成为
    /// 队首呈现。未知 id 无操作。
    public func resolve(id: UUID) {
        pending.removeAll { $0.id == id }
    }

    /// 用户取消：放弃该请求，不安装。未知 id 无操作。
    public func cancel(id: UUID) {
        resolve(id: id)
    }
}
