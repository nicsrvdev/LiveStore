// SourceRowState.swift — LiveStore P8-061
//
// 源行五态判定（纯逻辑，UI 工人按此渲染按钮）：
//   排队中 / 正在安装… / 更新 / 打开 / 获取（未安装）。
// 「是否已装」复用 `SourceBundleIDMatcher` 从已装记录推导，
// 不另写一套匹配（见 `SourceManagerStore.swift` 的匹配规则：
// 强匹配胜弱匹配、团队后缀剥离、已知扩展后缀不剥）。

import Foundation

/// 源行状态（UI 按此选按钮文案与动作）。
public enum SourceRowState: Sendable, Equatable {
    /// 未安装 →「获取」。
    case notInstalled
    /// 已装且无更新 →「打开」；携带已装记录（含 target
    /// 与已装 bundle ID，侧载打开须用重签后的真实 ID）。
    case installed(InstalledAppVersion)
    /// 有可用更新 →「更新」。
    case updateAvailable(SourceAppUpdate)
    /// 正在安装 →「正在安装…」。
    case installing
    /// 等装机槽 →「排队中」。
    case queued
}

/// 源行状态纯判定。
public enum SourceRowStateResolver {

    /// 行状态优先级：queued > installing > update > installed
    /// > notInstalled。安装中 / 排队中压过更新（更新按钮
    /// 在安装完成、重算后才出现，不与进行中状态抢按钮）。
    public static func resolve(
        installed: InstalledAppVersion?,
        update: SourceAppUpdate?,
        installing: Bool,
        queued: Bool
    ) -> SourceRowState {
        if queued { return .queued }
        if installing { return .installing }
        if let update { return .updateAvailable(update) }
        if let installed { return .installed(installed) }
        return .notInstalled
    }

    /// 从已装列表里给源应用找最佳匹配记录（复用
    /// `SourceBundleIDMatcher`，不另写匹配）：
    /// - 强匹配（原始 / 精确）胜弱匹配（剥团队后缀）；
    /// - 同强度下客人版与侧载版同时存在时优先客人版：
    ///   两者是同一应用的两份安装，打开客人版走容器内
    ///   舞台，不占 ID 签名名额、不用重签，是源内「打开」
    ///   的首选入口；侧载版只在无客人版时才作为打开对象。
    public static func installedRecord(
        for sourceBundleIdentifier: String,
        in installed: [InstalledAppVersion]
    ) -> InstalledAppVersion? {
        var best: InstalledAppVersion?
        var bestQuality: SourceBundleIDMatcher.MatchQuality?
        for record in installed {
            guard let quality = SourceBundleIDMatcher.matchQuality(
                installed: record,
                sourceBundleIdentifier: sourceBundleIdentifier
            ) else { continue }
            if let currentQuality = bestQuality {
                if quality < currentQuality { continue }
                if quality == currentQuality,
                   !prefersGuest(record, over: best) {
                    continue
                }
            }
            best = record
            bestQuality = quality
        }
        return best
    }

    /// 同匹配强度下是否优先候选记录：客人版胜侧载版；
    /// 目标均未知 / 相同时保持先出现者（列表顺序稳定）。
    private static func prefersGuest(
        _ candidate: InstalledAppVersion,
        over incumbent: InstalledAppVersion?
    ) -> Bool {
        guard let incumbent else { return true }
        return candidate.target == .guest && incumbent.target != .guest
    }
}
