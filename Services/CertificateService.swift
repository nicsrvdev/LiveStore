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

/// 登录后证书同步的结果。
///
/// 门户已有证书的私钥不在本机、无法直接加载进统一证书库，
/// 同步只有三条真实路径：本机已有可用证书（直接沿用）、
/// 本机有可用证书但无活动证书（设为活动）、本机无可用证书
/// （经门户为当前团队申请新证书）。绝不把「门户有证」伪装
/// 成本机已加载。
public enum CertificateSyncOutcome: Sendable, Equatable {
    /// 本机已有活动且可用的证书，未向门户申请新证。
    case alreadyActive(CertificateRecord)
    /// 本机已有可用证书，已把它设为活动证书。
    case activatedExisting(CertificateRecord)
    /// 本机无可用证书，已向门户申请新证书并设为活动。
    case created(CertificateRecord)

    /// 同步后活动证书的记录。
    public var record: CertificateRecord {
        switch self {
        case .alreadyActive(let record),
             .activatedExisting(let record),
             .created(let record):
            return record
        }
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

    /// 登录后同步证书：保证统一证书库里有一张可用的活动证书。
    ///
    /// 本机已有可用证书时沿用（不重复向门户申请、不烧证书
    /// 名额）；无可用证书时走 `generateCertificate()` 申请
    /// 新证——门户已有证书的私钥不在本机，无法直接加载。
    /// 未登录、达证书上限等失败如实抛出，绝不静默返回
    /// 「0 张」冒充同步成功。
    ///
    /// - Parameter expectedTeamIdentifier: 当前登录团队 ID；
    ///   非 nil 时只沿用属于该团队（或团队未知）的本机证书，
    ///   其它团队的证书不冒充当前团队可用。nil 表示不校验
    ///   团队（证书页手动获取）。
    /// - Returns: 同步结果（沿用 / 激活已有 / 新申请）。
    /// - Throws: 未登录或申请失败时抛出 Core 的 `AppError`。
    func syncCertificateFromPortal(
        expectedTeamIdentifier: String?
    ) async throws -> CertificateSyncOutcome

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

    /// 同步的默认实现（只用协议已有方法组合）；生产实现
    /// `CertificateServiceImpl` 覆盖此方法做并发合并，
    /// 逻辑本体共用 `CertificateSyncLogic`，不重复。
    func syncCertificateFromPortal(
        expectedTeamIdentifier: String?
    ) async throws -> CertificateSyncOutcome {
        try await CertificateSyncLogic.sync(
            service: self,
            expectedTeamIdentifier: expectedTeamIdentifier
        )
    }
}

/// 自动获取证书的触发判定（P8-027）。
///
/// 已登录但本机无可用活动证书时自动同步（启动恢复 /
/// 删证书后 / 进我的应用 / 导入前 / 账户页），不靠用户
/// 去设置手动获取。判定纯逻辑：未登录不触发、已有可用
/// 活动证书绝不触发（不重复申请烧名额）、同步进行中
/// 不重复触发、自动同步失败后退避期内不反复申请
/// （手动重新加载不受退避约束）。有可用证书但无活动
/// 证书时触发——同步只把它设为活动，不申请新证。
public enum CertificateAutoSyncDecision: Equatable, Sendable {
    /// 应自动同步。
    case sync
    /// 未登录（或会话已过期）：不触发，状态文案如实区分。
    case skipNotSignedIn
    /// 已有可用活动证书：绝不申请新证。
    case skipAlreadyHasUsableCertificate
    /// 已有同步在跑：等它完成，不重复触发。
    case skipInFlight
    /// 上次自动同步失败仍在退避期内。
    case skipBackoff(until: Date)
}

public enum CertificateAutoSyncLogic {

    /// 自动同步失败后的退避时长：达证书上限 / 网络失败
    /// 时不要每次进页面都再申请一次。
    public static let failureBackoff: TimeInterval = 15 * 60

    /// 触发判定。`certificates` 为本机全部证书记录
    /// （可用性在此按过期 / 吊销 / 团队再过滤，与
    /// `CertificateSyncLogic.sync` 同口径）。
    public static func decide(
        isSignedIn: Bool,
        certificates: [CertificateRecord],
        expectedTeamIdentifier: String?,
        isSyncing: Bool,
        lastFailureAt: Date?,
        now: Date
    ) -> CertificateAutoSyncDecision {
        guard isSignedIn else { return .skipNotSignedIn }
        let usable = certificates.filter { record in
            guard !record.isRevoked else { return false }
            if let expiryDate = record.expiryDate, expiryDate <= now {
                return false
            }
            guard let expectedTeamIdentifier,
                  let team = record.teamIdentifier,
                  !team.isEmpty
            else { return true }
            return team == expectedTeamIdentifier
        }
        if usable.contains(where: \.isActive) {
            return .skipAlreadyHasUsableCertificate
        }
        if isSyncing { return .skipInFlight }
        if let lastFailureAt {
            let until = lastFailureAt.addingTimeInterval(failureBackoff)
            if now < until { return .skipBackoff(until: until) }
        }
        return .sync
    }
}

/// 登录后证书同步的共享逻辑：登录自动同步、账户页一键
/// 重新加载、证书页「从登录的 Apple ID 获取证书」三处
/// 共用同一后端，不各写一份。
public enum CertificateSyncLogic {

    /// 执行同步（语义见 `CertificateService.syncCertificateFromPortal`）。
    public static func sync(
        service: any CertificateService,
        expectedTeamIdentifier: String?
    ) async throws -> CertificateSyncOutcome {
        let signable = try await service.listSignableCertificates()
            .filter { record in
                guard let expectedTeamIdentifier,
                      let team = record.teamIdentifier,
                      !team.isEmpty
                else { return true }
                return team == expectedTeamIdentifier
            }
        if let active = signable.first(where: \.isActive) {
            return .alreadyActive(active)
        }
        if let existing = signable.first {
            try await service.setActiveCertificate(certificateID: existing.id)
            var activated = existing
            activated.isActive = true
            return .activatedExisting(activated)
        }
        return .created(try await service.generateCertificate())
    }
}
