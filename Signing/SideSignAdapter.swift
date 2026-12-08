// SideSignAdapter.swift — LiveStore Phase 1 接口层
//
// 签名引擎适配层（SPI）。对应 FEATURE_INVENTORY §1 Signing · SideSign 自定义配置，
// 以及 §5 Runtime · IPA 安装 pipeline 中的重签步骤。
// 本文件把底层签名能力（SideSign / ZSign）包成 `SigningEngine` 背后的 SPI，
// Phase 2 负责实现；只定义协议，不引任何第三方包。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 底层签名 SPI。
///
/// 由 Phase 2 的适配器实现：把 `SigningEngine` 的调用翻译为底层签名库的操作。
/// SPI 的调用方只有 `SigningEngine` 的实现，不得被业务层直接调用。
public protocol SideSignServiceProvider: AnyObject, Sendable {
    /// 底层签名：对一个 .app 包签名。
    ///
    /// - Parameters:
    ///   - appURL: 待签名的 .app 目录 URL。
    ///   - certificateIdentifier: 证书标识。
    ///   - entitlements: 待注入的 Entitlements 数据（nil 表示不改写）。
    /// - Throws: 签名失败时抛出 Core 的 `AppError`。
    func signAppBundle(appURL: URL, certificateIdentifier: String, entitlements: Data?) async throws

    /// 底层签名：对单个 Mach-O 文件签名（tweak `.dylib` / `.framework`
    /// 可执行文件，Phase 3 Wave L block (b)）。
    ///
    /// 不依赖描述文件；Entitlements 为空。
    /// - Parameters:
    ///   - fileURLs: 待签名的文件 URL 列表。
    ///   - certificateIdentifier: 证书标识。
    /// - Throws: 签名失败时抛出 Core 的 `AppError`。
    func signFiles(fileURLs: [URL], certificateIdentifier: String) async throws

    /// 校验一个证书是否可用于签名。
    ///
    /// - Parameter certificateIdentifier: 证书标识。
    /// - Returns: 校验结果（true 为可用）。
    /// - Throws: 校验过程失败时抛出 Core 的 `AppError`。
    func validateCertificate(certificateIdentifier: String) async throws -> Bool

    /// 从 .p12 数据解析证书信息（不保存，只解析）。
    ///
    /// - Parameters:
    ///   - p12Data: .p12 文件数据。
    ///   - password: .p12 文件密码；为 nil 时只尝试空密码（与旧行为一致）。
    /// - Returns: 解析出的证书状态。
    /// - Throws: 解析失败时抛出 Core 的 `AppError`。
    func parseCertificate(p12Data: Data, password: String?) async throws -> CertificateStatus
}

// MARK: - 无密码重载（协议方法不允许默认参数，默认值由扩展提供）

public extension SideSignServiceProvider {
    func parseCertificate(p12Data: Data) async throws -> CertificateStatus {
        try await parseCertificate(p12Data: p12Data, password: nil)
    }
}
