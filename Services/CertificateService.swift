// CertificateService.swift — LiveStore Phase 1 接口层
//
// 证书服务接口。对应 FEATURE_INVENTORY §1 Signing · 证书列表 / 导入 / 导出 /
// 详情 / 删除 / 吊销 / 有效期跟踪。
// 本文件只定义协议与轻量值类型，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// `CertificateStatus` 的正式定义在 `Services/SigningService.swift`，此处只引用。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。

import Foundation

/// 证书记录。
///
/// 门户证书与本地证书的统一展示模型；不携带证书字节本身。
public struct CertificateRecord: Sendable, Equatable, Identifiable {
    /// 证书标识（序列号）。
    public var id: String
    /// 证书名称（若有）。
    public var name: String?
    /// 所属团队 ID（若有）。
    public var teamIdentifier: String?
    /// 过期日期（若有）。
    public var expiryDate: Date?
    /// 是否为当前活动证书。
    public var isActive: Bool
    /// 是否已吊销。
    public var isRevoked: Bool

    /// 创建一个证书记录。
    public init(
        id: String,
        name: String? = nil,
        teamIdentifier: String? = nil,
        expiryDate: Date? = nil,
        isActive: Bool = false,
        isRevoked: Bool = false
    ) {
        self.id = id
        self.name = name
        self.teamIdentifier = teamIdentifier
        self.expiryDate = expiryDate
        self.isActive = isActive
        self.isRevoked = isRevoked
    }
}

/// 证书服务协议。
///
/// 覆盖证书的查询、导入、导出、删除、设为活动与吊销；证书字节的落盘规则
/// 由 `Signing/CertificateStore.swift` 约束（Keychain-only，禁止 UserDefaults）。
public protocol CertificateService: AnyObject, Sendable {
    /// 列出全部本地证书。
    ///
    /// - Returns: 本地证书记录列表。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func listCertificates() async throws -> [CertificateRecord]

    /// 列出可用于签名的证书。
    ///
    /// - Returns: 可签名证书记录列表。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func listSignableCertificates() async throws -> [CertificateRecord]

    /// 查询一张证书的有效期状态。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Returns: 该证书的状态。
    /// - Throws: 证书不存在或查询失败时抛出 Core 的 `AppError`。
    func certificateStatus(certificateID: String) async throws -> CertificateStatus

    /// 查询最近一次过期的证书日期（供首页到期横幅使用）。
    ///
    /// - Returns: 最近的过期日期；无证书时为 nil。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func nextCertificateExpiry() async throws -> Date?

    /// 生成一张新证书（向 Apple 申请开发证书）。
    ///
    /// - Returns: 新证书的记录。
    /// - Throws: 申请失败时抛出 Core 的 `AppError`。
    func generateCertificate() async throws -> CertificateRecord

    /// 导入一张证书（.p12 解析 / 保存 / 设为活动证书）。
    ///
    /// - Parameters:
    ///   - fileURL: .p12 文件的本地 URL。
    ///   - password: .p12 文件密码；为 nil 时只尝试空密码（与旧行为一致）。
    ///     密码随证书一起只存 Keychain（供后续取回密钥用），绝不写入
    ///     UserDefaults 或日志；内存中的入参在调用结束后即丢弃。
    /// - Returns: 导入后证书的记录。
    /// - Throws: 解析或保存失败时抛出 Core 的 `AppError`。
    func importCertificate(from fileURL: URL, password: String?) async throws -> CertificateRecord

    /// 导出一张证书为 .p12 文件。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Returns: 导出后 .p12 文件的本地 URL。
    /// - Throws: 导出失败时抛出 Core 的 `AppError`。
    func exportCertificate(certificateID: String) async throws -> URL

    /// 删除一张本地证书。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func deleteCertificate(certificateID: String) async throws

    /// 把一张证书设为活动证书。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Throws: 设置失败时抛出 Core 的 `AppError`。
    func setActiveCertificate(certificateID: String) async throws

    /// 吊销一张证书（门户吊销 + 本地吊销确认）。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Throws: 吊销失败时抛出 Core 的 `AppError`。
    func revokeCertificate(certificateID: String) async throws
}

// MARK: - 无密码重载（协议方法不允许默认参数，默认值由扩展提供）

public extension CertificateService {
    func importCertificate(from fileURL: URL) async throws -> CertificateRecord {
        try await importCertificate(from: fileURL, password: nil)
    }
}
