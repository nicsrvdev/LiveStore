// StepProgress.swift — LiveStore Phase 5 Wave 4
//
// 单步进度卡状态模型（纯值类型；渲染留 Phase 7）：每任务一张嵌入
// 式卡，步序由模式决定——下载 4 步、Wi-Fi 刷新 4 步、跳转/工作流
// 刷新 6 步；开关步（关数据/开数据）只在真的会开关数据时出现。
// srv 2026-12-08 决定蜂窝不做直刷后，直连 4 步只剩 Wi-Fi，
// 蜂窝一律 6 步转跳形态，原 refreshDirect 步序已删除。
// 步序与管线阶段字符串同源映射，卡与管线不能漂移；模式在开关点
// 复评时可换序（`updateKind`），当前步按阶段重新定位。

import Foundation

/// 进度卡步序种类。
public enum StepProgressKind: String, Sendable, Equatable, CaseIterable {
    /// 下载/更新：准备 → 下载 → 签名 → 安装。
    case download
    /// Wi-Fi 刷新：准备 → 获取描述文件 → 注入描述文件 → 完成。
    case refreshWiFi
    /// 跳转刷新：准备 → 获取描述文件 → 关数据 → 注入描述文件 →
    /// 开数据 → 完成。
    case refreshJumps

    /// 由刷新模式推导步序（与模式判定同源）。
    public init(mode: RefreshMode) {
        switch mode {
        case .directWiFi, .unknownNetwork:
            // 不可知时管线不开关数据、整批诚实失败，步序不
            // 显示开关步（与实际执行一致）。
            self = .refreshWiFi
        case .workflowToggle, .shortcutJumps:
            self = .refreshJumps
        }
    }

    /// 步序（步标识 + 本地化标题 key）。
    public var steps: [(id: String, titleKey: String)] {
        switch self {
        case .download:
            return [
                ("prepare", "step.prepare"),
                ("download", "step.download"),
                ("sign", "step.sign"),
                ("install", "step.install"),
            ]
        case .refreshWiFi:
            return [
                ("prepare", "step.prepare"),
                ("fetchProfiles", "step.fetchProfiles"),
                ("injectProfiles", "step.injectProfiles"),
                ("finish", "step.finish"),
            ]
        case .refreshJumps:
            return [
                ("prepare", "step.prepare"),
                ("fetchProfiles", "step.fetchProfiles"),
                ("toggleOff", "step.toggleOff"),
                ("injectProfiles", "step.injectProfiles"),
                ("toggleOn", "step.toggleOn"),
                ("finish", "step.finish"),
            ]
        }
    }
}

/// 进度卡状态。
public struct StepProgressState: Sendable, Equatable {
    /// 步序种类。
    public var kind: StepProgressKind
    /// 当前步下标（0 起；等于步数表示全部完成）。
    public var currentIndex: Int
    /// 是否失败收尾。
    public var isFailed: Bool
    /// 说明文字覆盖 key（P8-036 自装挂起不可用时提示用户
    /// 上划回桌面）；nil 时说明由当前步派生。完成 / 失败
    /// 收尾时清除，不遮挡终态文案。
    public var noteOverrideKey: String?

    public init(
        kind: StepProgressKind,
        currentIndex: Int = 0,
        isFailed: Bool = false,
        noteOverrideKey: String? = nil
    ) {
        self.kind = kind
        self.currentIndex = currentIndex
        self.isFailed = isFailed
        self.noteOverrideKey = noteOverrideKey
    }

    /// 是否全部完成。
    public var isFinished: Bool {
        currentIndex >= kind.steps.count
    }

    /// 按管线阶段推进（阶段字符串与 RefreshServiceImpl 同源）。
    public mutating func advance(stage: String) {
        let stepID: String?
        switch stage {
        case "preparing": stepID = "prepare"
        case "fetchingProfiles": stepID = "fetchProfiles"
        case "togglingDataOff": stepID = kind == .refreshJumps ? "toggleOff" : "injectProfiles"
        case "injectingProfiles": stepID = "injectProfiles"
        case "togglingDataOn": stepID = kind == .refreshJumps ? "toggleOn" : "finish"
        case "finishing": stepID = "finish"
        case "downloading": stepID = "download"
        case "signing": stepID = "sign"
        case "installing":
            stepID = "install"
            noteOverrideKey = nil
        case "installingSelfInstallFallback":
            // P8-036：自装自动挂起不可用，停在安装步并把
            // 说明换成上划回桌面提示（不弹阻塞弹窗）。
            stepID = "install"
            noteOverrideKey = "stepcard.note.selfInstallFallback"
        default: stepID = nil
        }
        guard let stepID,
              let index = kind.steps.firstIndex(where: { $0.id == stepID }) else { return }
        currentIndex = max(currentIndex, index)
    }

    /// 全部完成。
    public mutating func complete() {
        currentIndex = kind.steps.count
        noteOverrideKey = nil
    }

    /// 失败收尾（停在当前步）。
    public mutating func fail() {
        isFailed = true
        noteOverrideKey = nil
    }

    /// 开关点复评模式时换序：按当前阶段语义重新定位，不倒退到
    /// 已过的注入步之前。
    public mutating func updateKind(_ newKind: StepProgressKind, stage: String) {
        guard newKind != kind else { return }
        kind = newKind
        currentIndex = 0
        advance(stage: stage)
    }
}
