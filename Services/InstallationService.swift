// InstallationService.swift — LiveStore Phase 1 接口层
//
// 统一安装管线接口。对应 FEATURE_INVENTORY §5 Runtime · IPA 安装 pipeline，
// 以及 §4 Container · Guest 导入 IPA / 已安装应用列表。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：任务类型为 Core 的 `UnifiedTask` / `TaskManager`，错误为 Core 的 `AppError`
// （本文件不重定义）。全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。

import Foundation

/// 安装目标类型。
///
/// 区分 Guest 安装与 ID 签名安装：两者走同一条管线（receive → parse → check →
/// sign → install → verify → record），但签名身份、落盘位置与后续刷新归属不同。
public enum InstallationTarget: String, Sendable, Equatable, CaseIterable {
    /// Guest 安装：装进 LiveContainer 容器内运行，不占用 ID 签名名额。
    case guest
    /// ID 签名安装：以 Apple ID 签名后作为已安装应用（My Apps）管理，占用 App ID 名额。
    case sideloaded
}

/// 安装管线阶段。
///
/// 与 Core `TaskStage` 的阶段划分保持一致（阶段名由 TaskManager 统一上报进度）。
public enum InstallationStage: String, Sendable, Equatable, CaseIterable {
    /// 接收安装来源（文件 / URL / 分享）。
    case receive
    /// 解析 IPA（元数据、Bundle ID、签名状态）。
    case parse
    /// 安装前检查（证书有效期、描述文件、App ID 上限等）。
    case check
    /// 重签。
    case sign
    /// 安装到目标位置。
    case install
    /// 安装后验证。
    case verify
    /// 落盘记录（数据库 / 刷新历史）。
    case record
}

/// 安装请求。
///
/// 由调用方（Store / 深链 / 快捷指令）构造，一次安装对应一个请求。
public struct InstallationRequest: Sendable, Equatable {
    /// 安装来源：本地 IPA 文件 URL，或远端下载 URL。
    public var sourceURL: URL
    /// 安装目标（Guest 或 ID 签名安装）。
    public var target: InstallationTarget
    /// 目标容器标识（Guest 安装时使用；ID 签名安装时为 nil）。
    public var containerIdentifier: String?
    /// 签名选项（ID 签名安装时使用；Guest 安装时忽略）。
    public var signingOptions: SigningOptions?
    /// 安装后是否自动启动应用。
    public var autoLaunchAfterInstall: Bool

    /// 创建一个安装请求。
    public init(
        sourceURL: URL,
        target: InstallationTarget,
        containerIdentifier: String? = nil,
        signingOptions: SigningOptions? = nil,
        autoLaunchAfterInstall: Bool = false
    ) {
        self.sourceURL = sourceURL
        self.target = target
        self.containerIdentifier = containerIdentifier
        self.signingOptions = signingOptions
        self.autoLaunchAfterInstall = autoLaunchAfterInstall
    }
}

/// 安装记录。
///
/// 管线 `record` 阶段落盘的结果摘要；完整记录由 Core 的 DatabaseStack 持有。
public struct InstallationRecord: Sendable, Equatable {
    /// 本次安装的任务标识（对应 Core `UnifiedTask` 的标识）。
    public var taskIdentifier: String
    /// 已安装应用的 Bundle ID。
    public var bundleIdentifier: String
    /// 安装目标。
    public var target: InstallationTarget
    /// 安装完成时间。
    public var installedAt: Date
    /// 描述文件（provisioning profile）过期日期
    /// （ID 签名安装时有值，取签名产物内嵌
    /// embedded.mobileprovision 的 ExpirationDate）。
    /// 列表剩余天数按它算：免费账号约 7 天；绝不能用
    /// 签名证书到期日（约 364 天）冒充。未知为 nil，
    /// 落盘时不覆盖已有过期日。
    public var profileExpirationDate: Date?
    /// 应用显示名（IPA 元数据；未知为 nil，落盘时回退 Bundle ID）。
    public var appName: String?
    /// 应用版本号（IPA 元数据；未知为 nil）。
    public var appVersion: String?
    /// 应用构建号（IPA 元数据 CFBundleVersion；未知为 nil）。
    /// 源更新判定在版本号相同时靠它区分新旧（如 1.0 (42)
    /// → 1.0 (43)），此前从未落盘，同版本新构建永远
    /// 判不出更新（真机 2026-12-12）。
    public var appBuildVersion: String?
    /// 应用图标数据（IPA 元数据；包内无可读图标文件时为 nil，
    /// 列表显示占位，不伪造图标）。
    public var iconData: Data?
    /// 应用扩展 Bundle ID 列表（IPA 元数据，原始 ID；
    /// 刷新时按重签候选解析）。nil = 本次不更新扩展行
    /// （宿主自条目 / 分步记录等无元数据路径）；非 nil
    /// 时落盘同步扩展行（重装增删扩展随之增删）。此前
    /// 扩展行从未落盘，普通侧载应用刷新拿不到扩展 ID、
    /// 单独注册的扩展 profile 无法续签。
    public var extensionBundleIdentifiers: [String]?

    /// 创建一个安装记录。
    public init(
        taskIdentifier: String,
        bundleIdentifier: String,
        target: InstallationTarget,
        installedAt: Date,
        profileExpirationDate: Date? = nil,
        appName: String? = nil,
        appVersion: String? = nil,
        appBuildVersion: String? = nil,
        iconData: Data? = nil,
        extensionBundleIdentifiers: [String]? = nil
    ) {
        self.taskIdentifier = taskIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.target = target
        self.installedAt = installedAt
        self.profileExpirationDate = profileExpirationDate
        self.appName = appName
        self.appVersion = appVersion
        self.appBuildVersion = appBuildVersion
        self.iconData = iconData
        self.extensionBundleIdentifiers = extensionBundleIdentifiers
    }
}

/// 统一安装服务协议。
///
/// 单一入口 `install(_:)` 按 receive → parse → check → sign → install → verify →
/// record 的顺序执行整条管线；各阶段方法暴露出来，供 Store 做分步展示、
/// 步骤卡驱动与失败定位使用。阶段进度通过 Core `TaskManager` 上报。
public protocol InstallationService: AnyObject, Sendable {
    /// 执行一次完整安装（整条管线）。
    ///
    /// P8-060：下载 → 解析 → 检查 → 签名并行跑，装机 → 验证 →
    /// 落盘串行进装机槽（先来后到）。已有安装在装机时，本次
    /// 调用在前半段完成后等待轮到自己再装机，不抛错；等待中
    /// 被取消时抛 `CancellationError`。
    ///
    /// - Parameter request: 安装请求。
    /// - Returns: 落盘后的安装记录。
    /// - Throws: 任一阶段失败时抛出 Core 的 `AppError`；调用方可通过任务状态查询失败阶段。
    func install(_ request: InstallationRequest) async throws -> InstallationRecord

    /// 管线阶段：接收安装来源。
    ///
    /// - Parameter request: 安装请求。
    /// - Returns: 已接收到本地的 IPA 文件 URL。
    /// - Throws: 来源不可读或下载失败时抛出 Core 的 `AppError`。
    func receive(_ request: InstallationRequest) async throws -> URL

    /// 管线阶段：解析 IPA。
    ///
    /// - Parameter ipaURL: 本地 IPA 文件 URL。
    /// - Returns: 解析出的 IPA 元数据。
    /// - Throws: 解析失败时抛出 Core 的 `AppError`。
    func parse(ipaURL: URL) async throws -> IPAMetadata

    /// 管线阶段：安装前检查。
    ///
    /// - Parameters:
    ///   - metadata: 解析出的 IPA 元数据。
    ///   - target: 安装目标。
    /// - Throws: 检查不通过时抛出 Core 的 `AppError`。
    func check(metadata: IPAMetadata, target: InstallationTarget) async throws

    /// 管线阶段：重签。
    ///
    /// - Parameters:
    ///   - ipaURL: 本地 IPA 文件 URL。
    ///   - options: 签名选项。
    /// - Returns: 重签后 IPA 的本地 URL。
    /// - Throws: 签名失败时抛出 Core 的 `AppError`。
    func sign(ipaURL: URL, options: SigningOptions) async throws -> URL

    /// 管线阶段：安装到目标位置。
    ///
    /// - Parameters:
    ///   - signedIPAURL: 重签后 IPA 的本地 URL。
    ///   - target: 安装目标。
    /// - Returns: 已安装应用的 Bundle ID。
    /// - Throws: 安装失败时抛出 Core 的 `AppError`。
    func installSignedIPA(_ signedIPAURL: URL, target: InstallationTarget) async throws -> String

    /// 管线阶段：安装后验证。
    ///
    /// - Parameter bundleID: 已安装应用的 Bundle ID。
    /// - Throws: 验证失败时抛出 Core 的 `AppError`。
    func verify(bundleID: String) async throws

    /// 管线阶段：落盘记录。
    ///
    /// - Parameter bundleID: 已安装应用的 Bundle ID。
    /// - Returns: 落盘后的安装记录。
    /// - Throws: 记录失败时抛出 Core 的 `AppError`。
    func record(bundleID: String) async throws -> InstallationRecord

    /// 取消一次进行中的安装（下载细线 ×）。
    ///
    /// `taskID` 为进度上报用的任务标识（与 `AppState` 下载进度
    /// 字典的键一致）。下载中取消会中断网络下载；其余阶段在
    /// 下一个阶段检查点中止、且不落盘记录。任务已结束或标识
    /// 不匹配时无操作。被取消的 `install(_:)` 抛
    /// `CancellationError`，任务状态记为 cancelled 而非 failed。
    func cancelInstall(taskID: UUID) async

    /// 取消全部安装：进行中的那次（同 `cancelInstall`）加上
    /// 队列里所有等待中的安装（P8-057；下载细线 × 的语义是
    /// 「取消全部进行中任务」，排队中的也算）。等待中的
    /// `install(_:)` 调用抛 `CancellationError`。
    func cancelAllInstalls() async
}
