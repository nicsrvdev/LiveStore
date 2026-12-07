// IPAService.swift — LiveStore Phase 1 接口层
//
// IPA 服务接口。对应 FEATURE_INVENTORY §5 Runtime · IPA 解析 / 打包 / 导出已签名 IPA，
// 以及 §4 Container · Guest 导入 IPA。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。

import Foundation

/// IPA 元数据。
///
/// 解析 IPA 后提取的展示与安装决策信息；不含包体本身。
public struct IPAMetadata: Sendable, Equatable {
    /// Bundle ID。
    public var bundleIdentifier: String
    /// 显示名称。
    public var displayName: String?
    /// 版本号（CFBundleShortVersionString）。
    public var version: String?
    /// 构建号（CFBundleVersion）。
    public var buildNumber: String?
    /// 最低系统版本要求（若有）。
    public var minimumOSVersion: String?
    /// 应用图标数据（PNG，若能提取到）。
    public var iconData: Data?
    /// 所需的权限 / Entitlements 摘要（若能提取到）。
    public var entitlementsSummary: [String]
    /// 包含的应用扩展 Bundle ID 列表。
    public var appExtensionBundleIDs: [String]

    /// 创建一个 IPA 元数据。
    public init(
        bundleIdentifier: String,
        displayName: String? = nil,
        version: String? = nil,
        buildNumber: String? = nil,
        minimumOSVersion: String? = nil,
        iconData: Data? = nil,
        entitlementsSummary: [String] = [],
        appExtensionBundleIDs: [String] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.buildNumber = buildNumber
        self.minimumOSVersion = minimumOSVersion
        self.iconData = iconData
        self.entitlementsSummary = entitlementsSummary
        self.appExtensionBundleIDs = appExtensionBundleIDs
    }
}

/// IPA 服务协议。
///
/// 封装 IPA 的解析、打包与导出；解压过程中的路径安全（zip-slip / Bundle ID
/// 遍历，审计 S3 / S4）由 Phase 2 实现时在解压层落实，本协议不放宽任何校验。
public protocol IPAService: AnyObject, Sendable {
    /// 解析一个 IPA 文件，提取元数据。
    ///
    /// - Parameter ipaURL: 本地 IPA 文件 URL。
    /// - Returns: 解析出的 IPA 元数据。
    /// - Throws: 解析失败时抛出 Core 的 `AppError`。
    func parseIPA(at ipaURL: URL) async throws -> IPAMetadata

    /// 解析一个已解包的 .app 目录，提取元数据。
    ///
    /// - Parameter appURL: 本地 .app 目录 URL。
    /// - Returns: 解析出的 IPA 元数据。
    /// - Throws: 解析失败时抛出 Core 的 `AppError`。
    func parseAppBundle(at appURL: URL) async throws -> IPAMetadata

    /// 把一个已签名的 .app 目录打包为 IPA 文件。
    ///
    /// - Parameter appURL: 已签名的 .app 目录 URL。
    /// - Returns: 打包后 IPA 文件的本地 URL。
    /// - Throws: 打包失败时抛出 Core 的 `AppError`。
    func createIPA(from appURL: URL) async throws -> URL

    /// 导出一个已签名 IPA（供分享 / 保存）。
    ///
    /// - Parameter bundleID: 已安装应用的 Bundle ID。
    /// - Returns: 导出后 IPA 文件的本地 URL。
    /// - Throws: 导出失败时抛出 Core 的 `AppError`。
    func exportSignedIPA(bundleID: String) async throws -> URL
}
