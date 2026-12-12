// OnboardingFlow.swift — 首次安装引导（srv 2026-12-12 下令，
// 原型 Space 已批准规格落真 App）
//
// iOS 激活式多步引导的纯逻辑：步骤顺序 / 流转、免责步
// 「滚动到底 + 手输同意语」门禁、定位授权状态映射。视图
// 在 UI/Views/OnboardingView.swift；真实授权触发复用
// PermissionCenter（通知 / 面容 ID）与 LocationKeepAlive
// （定位始终允许），本文件不碰系统 API，可单测。
//
// 步骤：免责声明（不可跳过）→ 定位 → 通知 → 面容 ID →
// 本地网络（srv 2026-12-12 补）→ Apple ID 登录（可选）→
// 完成汇总。权限拒绝不阻断继续，
// 状态诚实呈现（已拒绝 + 可去系统设置）。

import Foundation

/// 引导步骤（顺序即流转顺序）。
public enum OnboardingStep: Int, CaseIterable, Equatable, Sendable {
    case disclaimer
    case location
    case notifications
    case faceID
    case localNetwork
    case account
    case summary

    /// 下一步；末步返回 nil（完成由汇总页按钮落标记）。
    public var next: OnboardingStep? {
        OnboardingStep(rawValue: rawValue + 1)
    }

    /// 上一步；首步返回 nil（免责步无返回、不可跳过）。
    public var previous: OnboardingStep? {
        OnboardingStep(rawValue: rawValue - 1)
    }

    /// 进度指示位置（0 起）与总数。
    public var progressIndex: Int { rawValue }
    public static var progressCount: Int { allCases.count }
}

/// 免责步门禁（纯判定）：全文滚动到底且手输同意语与
/// 目标文案一致才可继续。粘贴在输入控件层拦截
/// （NoPasteTextField 禁 paste 动作）；此处只判结果，
/// 不对输入来源做不可靠推断（拼音候选上屏一次多字是
/// 正常手输，不能按长度变化误杀）。
public enum OnboardingDisclaimerGate {

    /// 输入是否与同意语一致：去首尾空白后不区分大小写
    /// 全等（英文同意语大小写不敏感；中文无大小写）。
    public static func phraseMatches(input: String, phrase: String) -> Bool {
        let trimmedInput = input.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let trimmedPhrase = phrase.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmedPhrase.isEmpty else { return false }
        return trimmedInput.caseInsensitiveCompare(trimmedPhrase)
            == .orderedSame
    }

    /// 是否可离开免责步：滚动到底与手输一致缺一不可。
    public static func canContinue(
        scrolledToBottom: Bool,
        input: String,
        phrase: String
    ) -> Bool {
        scrolledToBottom && phraseMatches(input: input, phrase: phrase)
    }
}

/// 定位授权状态映射（纯函数）：输入 CLAuthorizationStatus
/// 原始值（0 未决定 / 1 受限 / 2 已拒绝 / 3 始终允许 /
/// 4 使用期间），输出与其它权限共用的 PermissionStatus。
/// 保活需要「始终允许」：使用期间只算部分授权，状态记
/// .unknown 并由 UI 说明需升级为始终（不伪造已授权）。
public enum OnboardingLocationDecision {

    public static func status(
        authorizationRawValue: Int
    ) -> PermissionStatus {
        switch authorizationRawValue {
        case 3: return .authorized
        case 2: return .denied
        case 1: return .restricted
        case 4: return .unknown
        default: return .notDetermined
        }
    }

    /// 点按定位行动作：未决定 → 请求始终授权；使用期间 →
    /// 再次请求触发系统升级提示；已拒绝 / 受限 → 系统
    /// 不再弹窗，去系统设置；已始终允许 → 系统设置管理。
    public static func tapAction(
        authorizationRawValue: Int
    ) -> PermissionTapAction {
        switch authorizationRawValue {
        case 0, 4: return .request
        case 1, 2, 3: return .openSettings
        default: return .request
        }
    }
}
