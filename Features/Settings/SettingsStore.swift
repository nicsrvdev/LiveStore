// SettingsStore.swift — LiveStore Phase 1 接口层
//
// 设置（Settings）Store 协议。只暴露读状态快照 + 触发动作的方法签名，
// 不含 SwiftUI View，不含方法实现；实现在 Phase 2。
// Features 之间只通过 Services 协议通信，本文件不引用其他 Features 的类型。
// 依赖约定：错误类型为 Core 的 `AppError`，配置类型为 Core 的 `Configuration`
// （本文件不重定义）。全部方法均为 async / async throws，不用 completion 回调。
// 状态：Pending。
//
// 对应 FEATURE_INVENTORY 行：
// - FEATURE_INVENTORY §7 Settings · 设置根页（账号/显示/应用刷新/使用说明/技术细节/Beta/高级/诊断/页脚分区）
// - FEATURE_INVENTORY §7 Settings · 换应用图标（多套图标）
// - FEATURE_INVENTORY §7 Settings · 禁用应用数量限制（10 个 App ID 上限提示开关）
// - FEATURE_INVENTORY §7 Settings · Beta 更新开关
// - FEATURE_INVENTORY §7 Settings · 错误日志查看 / 错误详情
// - FEATURE_INVENTORY §7 Settings · 控制台日志查看（TechyThings）
// - FEATURE_INVENTORY §7 Settings · 操作日志开关（日志级别控制）
// - FEATURE_INVENTORY §7 Settings · 缓存管理页（查看/清理缓存）
// - FEATURE_INVENTORY §7 Settings · 存储浏览器（目录浏览 / 文件查看）
// - FEATURE_INVENTORY §7 Settings · 主题选择
// - FEATURE_INVENTORY §7 Settings · 用户自定义（验证开关、Info.plist/AppID/扩展自定义、默认导入模式、IPA 优先）
// - FEATURE_INVENTORY §7 Settings · 开发者服务页（App ID / 证书 / 设备 / Profile / App Group 门户管理入口）
// - FEATURE_INVENTORY §7 Settings · 证书管理页（本地证书增删改查入口）
// - FEATURE_INVENTORY §7 Settings · 配对文件管理页（查看/编辑/删除/导入）
// - FEATURE_INVENTORY §7 Settings · SideJITServer 配置页
// - FEATURE_INVENTORY §7 Settings · 备份与恢复页（导出/导入加密备份）
// - FEATURE_INVENTORY §7 Settings · 许可证页
// - FEATURE_INVENTORY §7 Settings · 关于页 / 赞助头（Patreon）
// - FEATURE_INVENTORY §7 Settings · LiveStore 设置页（容器设置 + 签名设置两大默认展开分类，子分类为独立页）
// - FEATURE_INVENTORY §7 Settings · LC 子分类：证书 / 自动续签 / 多任务 / JIT / 外观 / 静默 / 存储 / 开发者
// - FEATURE_INVENTORY §7 Settings · LC 外观设置（动态颜色、深色图标、快捷图标描边）
// - FEATURE_INVENTORY §7 Settings · LC 静默切换应用 / 静默打开网页（不弹窗确认）
// - FEATURE_INVENTORY §7 Settings · LC 开发者开关（注入自身、启动忽略 JIT、退出保持选中、等待调试器、与 LiveProcess 共享私有数据、禁用看门狗）
// - FEATURE_INVENTORY §7 Settings · LC 多任务设置（模式、启动即多任务、最大化、单应用舞台、隐藏窗口栏、PiP 自动结束等）
// - FEATURE_INVENTORY §7 Settings · LC 保活设置 / 保活日志
// - FEATURE_INVENTORY §7 Settings · LC 证书设置（证书导入/导出到 Documents、Team ID 检查）
// - FEATURE_INVENTORY §7 Settings · 允许 Siri 刷新应用（Siri 快捷指令入口按钮）
// - FEATURE_INVENTORY §7 Settings · 使用说明页（How it works）

import Combine
import Foundation

/// 设置状态快照（只读）。
///
/// 设置项本身由 Core 的 `Configuration` 持有；本快照只暴露设置页
/// 需要展示的派生状态，设置值的读写走 `Configuration`，不在此重复定义。
public struct SettingsSnapshot: Sendable, Equatable {
    /// 应用版本号（展示用）。
    public var appVersion: String
    /// 是否已登录（账号区展示）。
    public var isSignedIn: Bool

    /// 创建一个设置状态快照。
    public init(appVersion: String = "", isSignedIn: Bool = false) {
        self.appVersion = appVersion
        self.isSignedIn = isSignedIn
    }
}

/// 设置 Store 协议。
@MainActor
public protocol SettingsStore: AnyObject, ObservableObject {
    /// 当前设置状态快照（只读）。
    var snapshot: SettingsSnapshot { get }

    /// 刷新设置页展示状态。
    ///
    /// - Throws: 刷新失败时抛出 Core 的 `AppError`。
    func refreshSettings() async throws

    /// 清理应用缓存。
    ///
    /// - Throws: 清理失败时抛出 Core 的 `AppError`。
    func clearCache() async throws
}
