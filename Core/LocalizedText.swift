import Foundation

/// 下层本地化入口：供 Core / Services 等不能引用 UI 层 `LS()` 的模块使用。
///
/// 语义与 UI 层 `LS()` 一致：查主 bundle 的 `Localizable` 表
/// （`UI/Strings/Localizable.xcstrings`，点分 id 式 key），
/// 缺键时回退为 key 本身——不崩溃、不返回空串，缺键在界面上一眼可见。
///
/// 带参数的文案在 xcstrings 中用位置占位符（`%1$@` / `%1$lld`），
/// en 与 zh-Hans 可各自安排语序；调用方按 key 约定的顺序传参。
/// 参数类型须与占位符匹配：字符串用 `%@`，`Int` 用 `%lld`。
public enum LocalizedText {

    /// 取本地化文案并按位置占位符填入参数。
    public static func string(_ key: String, _ arguments: CVarArg...) -> String {
        resolve(key: key, bundle: .main, arguments: arguments)
    }

    /// 可注入 bundle 的解析入口（测试用替身 bundle 验证缺键回退）。
    static func resolve(key: String, bundle: Bundle, arguments: [CVarArg]) -> String {
        let template = bundle.localizedString(forKey: key, value: nil, table: nil)
        // 缺键时 localizedString 原样返回 key，与 LS() / NSLocalizedString 一致。
        guard template != key else { return key }
        return format(template: template, arguments: arguments)
    }

    /// 模板格式化：无参数时原样返回，避免模板中的字面 `%` 被误解析。
    static func format(template: String, arguments: [CVarArg]) -> String {
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: .current, arguments: arguments)
    }
}
