// StepProgress.swift — LiveStore Phase 5 Wave 4
//
// 单步进度卡状态模型（纯值类型；渲染留 Phase 7）：每任务一张嵌入
// 式卡，步序由模式决定——下载 4 步、Wi-Fi 刷新 4 步、跳转/工作流
// 刷新 6 步；开关步（关数据/开数据）只在真的会开关数据时出现。
// srv 2026-12-08 决定蜂窝不做直刷后，直连 4 步只剩 Wi-Fi，
// 蜂窝一律 6 步转跳形态，原 refreshDirect 步序已删除。
// 步序与管线阶段字符串同源映射，卡与管线不能漂移；模式在开关点
// 复评时可换序（`updateKind`），当前步按阶段重新定位。
// 建卡探测与管线实际模式不一致时（双探测，D3），管线补发
// `mode:<RefreshMode.rawValue>` 阶段事件，`advance` 据此
// 调 `updateKind` 跟随修正；现有管线阶段不带模式（Wi-Fi
// 与转跳都发 toggling 阶段），补发为管线侧跨界需求。
// 阶段按卡种类过滤（D7）：下载专属阶段不推进刷新卡、
// 刷新专属阶段不推进下载卡，避免并发任务串卡。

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
    /// 最近一次管线阶段（mode 事件换序时按它重新定位）。
    public var lastStage: String?

    public init(
        kind: StepProgressKind,
        currentIndex: Int = 0,
        isFailed: Bool = false,
        noteOverrideKey: String? = nil,
        lastStage: String? = nil
    ) {
        self.kind = kind
        self.currentIndex = currentIndex
        self.isFailed = isFailed
        self.noteOverrideKey = noteOverrideKey
        self.lastStage = lastStage
    }

    /// 是否全部完成。
    public var isFinished: Bool {
        currentIndex >= kind.steps.count
    }

    /// 按管线阶段推进（阶段字符串与 RefreshServiceImpl 同源）。
    /// `mode:<rawValue>` 为管线实际模式事件：步序跟随修正
    /// （D3，见文件头）。与卡种类不匹配的阶段忽略（D7）。
    public mutating func advance(stage: String) {
        if stage.hasPrefix("mode:") {
            guard let mode = RefreshMode(
                rawValue: String(stage.dropFirst("mode:".count))
            ) else { return }
            updateKind(
                StepProgressKind(mode: mode),
                stage: lastStage ?? "preparing"
            )
            return
        }
        let isRefreshKind = kind == .refreshWiFi || kind == .refreshJumps
        let stepID: String?
        switch stage {
        case "preparing": stepID = "prepare"
        case "fetchingProfiles": stepID = isRefreshKind ? "fetchProfiles" : nil
        case "togglingDataOff":
            stepID = isRefreshKind
                ? (kind == .refreshJumps ? "toggleOff" : "injectProfiles")
                : nil
        case "injectingProfiles": stepID = isRefreshKind ? "injectProfiles" : nil
        case "togglingDataOn":
            stepID = isRefreshKind
                ? (kind == .refreshJumps ? "toggleOn" : "finish")
                : nil
        case "finishing": stepID = "finish"
        case "downloading": stepID = kind == .download ? "download" : nil
        case "signing": stepID = kind == .download ? "sign" : nil
        case "installing":
            stepID = kind == .download ? "install" : nil
            if stepID != nil { noteOverrideKey = nil }
        case "installingSelfInstallFallback":
            // P8-036：自装自动挂起不可用，停在安装步并把
            // 说明换成上划回桌面提示（不弹阻塞弹窗）。
            stepID = kind == .download ? "install" : nil
            if stepID != nil {
                noteOverrideKey = "stepcard.note.selfInstallFallback"
            }
        default: stepID = nil
        }
        guard let stepID,
              let index = kind.steps.firstIndex(where: { $0.id == stepID }) else { return }
        lastStage = stage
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

    /// 开关点复评模式时换序：按当前阶段语义重新定位。
    /// 只在刷新步序之间换（下载卡不参与模式修正）；阶段
    /// 在新步序无对应步时保持进度比例位置（夹到末步前），
    /// 不倒退回准备步冒充未开始。
    public mutating func updateKind(_ newKind: StepProgressKind, stage: String) {
        guard newKind != kind,
              kind == .refreshWiFi || kind == .refreshJumps,
              newKind == .refreshWiFi || newKind == .refreshJumps
        else { return }
        var probe = StepProgressState(kind: newKind)
        probe.advance(stage: stage)
        kind = newKind
        if probe.lastStage != nil {
            currentIndex = probe.currentIndex
        } else {
            currentIndex = min(currentIndex, newKind.steps.count - 1)
        }
    }
}
