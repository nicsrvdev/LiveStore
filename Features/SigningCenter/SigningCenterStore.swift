// SigningCenterStore.swift — LiveStore Phase 1 接口层
//
// 签名中心（SigningCenter）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`（本文件不重定义）。
// 全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §1 Signing · Apple ID 登录（密码 + 双重验证，含受信任设备/电话验证码）
// - FEATURE_INVENTORY §1 Signing · 会话获取 / 刷新 / 异常恢复
// - FEATURE_INVENTORY §1 Signing · 团队选择 / 切换 / 当前团队解析
// - FEATURE_INVENTORY §1 Signing · 登出 / 停用当前账号与团队
// - FEATURE_INVENTORY §1 Signing · 账号状态行（名称/团队/邮箱/类型）与账号验证提示
// - FEATURE_INVENTORY §1 Signing · Provisioning Profile 获取 / 创建 / 更新 / 下载 / 删除（门户）
// - FEATURE_INVENTORY §1 Signing · Profile 本地管理 / 按 Bundle ID 分配 / stale 分配清理
// - FEATURE_INVENTORY §1 Signing · App ID 查询 / 创建 / 更新 / 删除（门户，含 10 个/7 天上限的复用逻辑）
// - FEATURE_INVENTORY §1 Signing · 设备注册 / 更新 / 禁用 / 删除（门户）
// - FEATURE_INVENTORY §1 Signing · App Group 查询 / 创建 / 更新 / 分配 / 删除（门户）
// - FEATURE_INVENTORY §1 Signing · 认证设备（受信任设备）查询 / 移除
// - FEATURE_INVENTORY §1 Signing · 账号导入 / 导出（含 ADI 重置）
// - FEATURE_INVENTORY §1 Signing · Anisette 数据获取（远程服务器 / 本地设备）
// - FEATURE_INVENTORY §1 Signing · Anisette 服务器列表管理 / 远程同步 / 每日同步 / 失败重试同步
// - FEATURE_INVENTORY §1 Signing · Anisette 配置导入 / 导出 / 重置（文件）
// - FEATURE_INVENTORY §1 Signing · SideSign 自定义配置（签名参数）

import Combine
import Foundation

/// 账号状态快照（只读）。
public struct SigningCenterSnapshot: Sendable, Equatable {
    /// 是否已登录。
    public var isSignedIn: Bool
    /// 账号名称（nil 表示未登录）。
    public var accountName: String?
    /// 账号邮箱（nil 表示未登录）。
    public var accountEmail: String?
    /// 当前团队 ID（nil 表示未选择）。
    public var teamIdentifier: String?
    /// 账号是否需要验证。
    public var needsVerification: Bool

    /// 创建一个账号状态快照。
    public init(
        isSignedIn: Bool = false,
        accountName: String? = nil,
        accountEmail: String? = nil,
        teamIdentifier: String? = nil,
        needsVerification: Bool = false
    ) {
        self.isSignedIn = isSignedIn
        self.accountName = accountName
        self.accountEmail = accountEmail
        self.teamIdentifier = teamIdentifier
        self.needsVerification = needsVerification
    }
}

/// 签名中心 Store 协议。
@MainActor
public protocol SigningCenterStore: AnyObject, ObservableObject {
    /// 当前签名中心状态快照（只读）。
    var snapshot: SigningCenterSnapshot { get }

    /// 刷新账号状态（会话 / 团队 / 验证提示）。
    ///
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refreshAccountStatus() async throws

    /// 登出当前账号。
    ///
    /// - Throws: 登出失败时抛出 Core 的 `AppError`。
    func signOut() async throws

    /// 切换当前团队。
    ///
    /// - Parameter teamIdentifier: 目标团队 ID。
    /// - Throws: 切换失败时抛出 Core 的 `AppError`。
    func switchTeam(teamIdentifier: String) async throws
}
