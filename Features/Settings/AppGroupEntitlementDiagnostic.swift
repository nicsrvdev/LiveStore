// AppGroupEntitlementDiagnostic.swift — LiveStore 诊断判别
//
// 设置诊断页「App Group 授权」只读行的文案组装（纯函数，可单测）。
//
// 数据来源只有 `Configuration.appGroupDiagnostic` 诊断串：
// entitled 列表在 Configuration 内部私有，本层不改其解析逻辑、
// 不另开访问器，只解析诊断串中 `entitled=[...]` 一段（空列表
// 在诊断串里写成 `entitled=[none]`）。宿主签名缺
// application-groups 时列表为空，诊断页必须明确显示「无 /
// None」，不能留空让人猜是没加载还是真没有。

import Foundation

public enum AppGroupEntitlementDiagnostic {

    /// 从诊断串解析 entitled 列表。
    ///
    /// 诊断串形态：`group=<id> entitled=[<id>,<id>] container=...
    /// writable=...`，空列表为 `entitled=[none]`。解析不到
    /// `entitled=[...]` 段（格式变化 / 截断）时返回空数组，
    /// 展示侧按「无」处理——宁可如实报无，不编造授权。
    public static func entitledIdentifiers(
        fromDiagnostic diagnostic: String
    ) -> [String] {
        guard let open = diagnostic.range(of: "entitled=["),
              let close = diagnostic[open.upperBound...].firstIndex(of: "]")
        else {
            return []
        }
        let inner = diagnostic[open.upperBound..<close]
        return inner
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "none" }
    }

    /// 诊断行展示文案：空列表显示 `noneText`（本地化的
    /// 「无 / None」）；非空逐行列出全部 entitled group，
    /// 截图即可判别宿主到底有没有 application-groups、
    /// 有的是裸值还是 team 后缀形。
    public static func displayText(
        entitledIdentifiers: [String],
        noneText: String
    ) -> String {
        entitledIdentifiers.isEmpty
            ? noneText
            : entitledIdentifiers.joined(separator: "\n")
    }

    /// 诊断串直达展示文案（解析 + 组装）。
    public static func displayText(
        fromDiagnostic diagnostic: String,
        noneText: String
    ) -> String {
        displayText(
            entitledIdentifiers: entitledIdentifiers(
                fromDiagnostic: diagnostic
            ),
            noneText: noneText
        )
    }
}
