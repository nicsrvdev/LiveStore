// WidgetStrings.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 扩展侧本地化入口：语义与主 App 的 `LS()` / `LocalizedText`
// 一致（查本 bundle 的 `Localizable` 表、点分 id 式 key、缺键
// 回退为 key 本身）。扩展不能引用 UI / Core 层，故在此自备一份；
// `Localizable.xcstrings` 须同时进主 App 与 Widget 两个 target
// 的资源（协调者 pbxproj 串行事项），两边共用同一张表。
//
// 带参数文案在 xcstrings 中用位置占位符（`%1$lld` 等），
// 调用方按 key 约定顺序传参；无参数时原样返回，避免模板里的
// 字面 `%` 被误解析。

import Foundation

func WLS(_ key: String, _ arguments: CVarArg...) -> String {
    let template = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    guard template != key, !arguments.isEmpty else { return template }
    return String(format: template, locale: .current, arguments: arguments)
}
