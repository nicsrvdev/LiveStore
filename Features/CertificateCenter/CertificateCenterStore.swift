// CertificateCenterStore.swift — LiveStore Phase 1 接口层
//
// 证书中心（CertificateCenter）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §1 Signing · 证书生成（向 Apple 申请开发证书）
// - FEATURE_INVENTORY §1 Signing · 证书列表 / 查询（门户 + 本地）
// - FEATURE_INVENTORY §1 Signing · 证书导入（.p12 解析 / 保存 / 设为活动证书）
// - FEATURE_INVENTORY §1 Signing · 证书导出（.p12 导出 / 导出对话）
// - FEATURE_INVENTORY §1 Signing · 证书详情 / 删除 / 设为活动 / 可签名证书列表
// - FEATURE_INVENTORY §1 Signing · 证书吊销（门户吊销 + 本地吊销确认）
// - FEATURE_INVENTORY §1 Signing · 证书有效期跟踪 / 到期警告通知 / 首页到期横幅
// - FEATURE_INVENTORY §1 Signing · 代码签名验证（安装前校验证书/描述文件是否过期）
// - FEATURE_INVENTORY §1 Signing · OCSP / 吊销在线校验（WWDR 中间证书、直接 OCSP 查询）
// - FEATURE_INVENTORY §1 Signing · [FORK] 证书验证容差（过期/吊销判断放宽）

import Combine
import Foundation

/// 证书中心状态快照（只读）。
public struct CertificateCenterSnapshot: Sendable, Equatable {
    /// 本地证书列表。
    public var certificates: [CertificateRecord]
    /// 当前活动证书标识（nil 表示无活动证书）。
    public var activeCertificateID: String?

    /// 创建一个证书中心状态快照。
    public init(certificates: [CertificateRecord] = [], activeCertificateID: String? = nil) {
        self.certificates = certificates
        self.activeCertificateID = activeCertificateID
    }
}

/// 证书中心 Store 协议。
@MainActor
public protocol CertificateCenterStore: AnyObject, ObservableObject {
    /// 当前证书中心状态快照（只读）。
    var snapshot: CertificateCenterSnapshot { get }

    /// 刷新证书列表。
    ///
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func refreshCertificates() async throws

    /// 生成一张新证书。
    ///
    /// - Throws: 生成失败时抛出 Core 的 `AppError`。
    func generateCertificate() async throws

    /// 导入一张证书。
    ///
    /// - Parameter fileURL: .p12 文件的本地 URL。
    /// - Throws: 导入失败时抛出 Core 的 `AppError`。
    func importCertificate(from fileURL: URL) async throws

    /// 导出一张证书。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Returns: 导出后 .p12 文件的本地 URL。
    /// - Throws: 导出失败时抛出 Core 的 `AppError`。
    func exportCertificate(certificateID: String) async throws -> URL

    /// 删除一张证书。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func deleteCertificate(certificateID: String) async throws

    /// 把一张证书设为活动证书。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Throws: 设置失败时抛出 Core 的 `AppError`。
    func setActiveCertificate(certificateID: String) async throws

    /// 吊销一张证书。
    ///
    /// - Parameter certificateID: 证书标识（序列号）。
    /// - Throws: 吊销失败时抛出 Core 的 `AppError`。
    func revokeCertificate(certificateID: String) async throws
}
