// LoopbackControlShortcut.swift
//
// 单指令回环控制的纯函数层：回环开 / 关、关回环并打开
// 代理与蜂窝数据关 / 开五个动作合并到同一支用户快捷
// 指令，靠文本参数区分。
// 本文件只做动作 → 文本参数与 shortcuts:// URL 构造，
// 不读配置、不跳转、不探测；执行方（自动回环协调器与
// 蜂窝数据开关管理器）传配置里的指令名进来。
//
// 文本参数与默认指令名是与用户快捷指令约定的协议常量，
// 不是用户文案，不走 xcstrings（validate.py 对本文件
// 有窄豁免并钉死五个参数原文）。

import Foundation

/// 单指令的五个动作（文本参数精确值见 `textParameter`）。
public enum LoopbackControlAction: String, Sendable, Equatable, CaseIterable {
    /// 开启回环。
    case openLoopback
    /// 关闭回环（指令侧在此分支内含重启代理，App 只发参数）。
    case closeLoopback
    /// 关闭回环并打开代理 VPN（收尾选「关闭回环并打开
    /// 代理」时发；指令侧关回环后打开代理，App 只发参数）。
    case closeLoopbackAndOpenProxy
    /// 关闭蜂窝数据（顺带开启回环，指令侧行为）。
    case turnOffCellular
    /// 开启蜂窝数据（顺带关闭回环并重启代理，指令侧行为）。
    case turnOnCellular

    /// 传给快捷指令的文本参数（与指令内分支判断逐字一致，
    /// 不得改写、不得本地化）。
    public var textParameter: String {
        switch self {
        case .openLoopback:
            return "开回环"
        case .closeLoopback:
            return "关回环"
        case .closeLoopbackAndOpenProxy:
            return "关回环开代理"
        case .turnOffCellular:
            return "关蜂窝"
        case .turnOnCellular:
            return "开蜂窝"
        }
    }
}

/// 单指令 URL 构造（纯函数）。
public enum LoopbackControlShortcut {

    /// 默认指令名（配置未填写时的默认值；用户在快捷指令
    /// App 里建同名指令，或在设置里改成自己的指令名）。
    public static let defaultShortcutName = "蜂窝回环控制"

    /// 清洗指令名（去控制字符 / 换行 / 首尾空白）；清洗后
    /// 为空返回 nil，调用方据此诚实提示未配置，不拿空名
    /// 乱跳（与旧多指令时代的空名口径一致）。
    public static func sanitizedName(_ name: String) -> String? {
        var sanitized = name
            .components(separatedBy: .controlCharacters).joined()
        sanitized = sanitized.replacingOccurrences(of: "\n", with: "")
        sanitized = sanitized.replacingOccurrences(of: "\r", with: "")
        sanitized = sanitized.trimmingCharacters(in: .whitespaces)
        return sanitized.isEmpty ? nil : sanitized
    }

    /// `shortcuts://run-shortcut?name=<名>&input=text&text=<参数>`
    /// URL（URLComponents 编码）；指令名清洗后为空返回 nil。
    public static func url(
        shortcutName: String,
        action: LoopbackControlAction
    ) -> URL? {
        guard let name = sanitizedName(shortcutName) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: name),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: action.textParameter),
        ]
        return components.url
    }
}

/// 自动回环收尾选择（设置「完成后」，srv 2026-12-13）：
/// 操作完成后关自己开的回环，或关回环并自动打开代理
/// VPN。手动开的回环不接管不关的原则不变——没自己开
/// 就不发收尾参数，本枚举只决定自己开时发哪种。
public enum AutoLoopbackFinishAction: String, Sendable, Equatable, CaseIterable {
    /// 关闭回环（默认）。
    case closeLoopback
    /// 关闭回环并打开代理。
    case closeLoopbackAndOpenProxy

    /// 从配置原始值解析；未知 / 空回落默认关闭回环。
    public static func parse(rawValue: String) -> AutoLoopbackFinishAction {
        AutoLoopbackFinishAction(rawValue: rawValue) ?? .closeLoopback
    }

    /// 对应的单指令动作。
    public var controlAction: LoopbackControlAction {
        switch self {
        case .closeLoopback:
            return .closeLoopback
        case .closeLoopbackAndOpenProxy:
            return .closeLoopbackAndOpenProxy
        }
    }
}
