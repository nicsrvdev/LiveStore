// CertificateStore.swift — LiveStore Phase 1 接口层
//
// 证书存储协议。对应 FEATURE_INVENTORY §1 Signing · 证书导入 / 证书列表，
// 以及 §9 Data · App Group / Keychain 共享容器（证书侧）。
// 硬性规则（审计 S2）：证书字节与密码只写入 Keychain，明确禁止任何
// UserDefaults 证书入口——任何把证书（.p12 字节）或证书密码写入
// UserDefaults（标准 suite 或 App Group suite）的实现都是违规的，
// 迁移时旧的明文副本必须删除，只留“已导入”布尔值。
// 本文件只定义协议，不含实现；实现在 Phase 2。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending.

import Foundation

/// 证书存储协议（Keychain-only）。
///
/// 所有写入操作只落 Keychain；读取也只从 Keychain 读。
/// 禁止：UserDefaults 证书入口（写 .p12 字节、写证书密码、写私钥均禁止）。
public protocol CertificateStore: AnyObject, Sendable {
    /// 保存一张证书到 Keychain。
    ///
    /// - Parameters:
    ///   - p12Data: .p12 文件数据。
    ///   - password: 证书密码。
    ///   - identifier: 证书标识（序列号）。
    /// - Throws: 保存失败时抛出 Core 的 `AppError`。
    /// - Note: 只写 Keychain；不得写入 UserDefaults。
    func saveCertificate(p12Data: Data, password: String, identifier: String) async throws

    /// 从 Keychain 读取一张证书。
    ///
    /// - Parameter identifier: 证书标识（序列号）。
    /// - Returns: .p12 文件数据。
    /// - Throws: 证书不存在或读取失败时抛出 Core 的 `AppError`。
    func loadCertificate(identifier: String) async throws -> Data

    /// 从 Keychain 读取一张证书的密码。
    ///
    /// - Parameter identifier: 证书标识（序列号）。
    /// - Returns: 证书密码。
    /// - Throws: 密码不存在或读取失败时抛出 Core 的 `AppError`。
    func loadCertificatePassword(identifier: String) async throws -> String

    /// 从 Keychain 删除一张证书及其密码。
    ///
    /// - Parameter identifier: 证书标识（序列号）。
    /// - Throws: 删除失败时抛出 Core 的 `AppError`。
    func deleteCertificate(identifier: String) async throws

    /// 列出 Keychain 中全部证书的标识。
    ///
    /// - Returns: 证书标识列表。
    /// - Throws: 查询失败时抛出 Core 的 `AppError`。
    func listCertificateIdentifiers() async throws -> [String]
}
