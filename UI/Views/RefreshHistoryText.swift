import Foundation

// MARK: - RefreshHistoryText（刷新历史文案派生）
//
// My Apps 刷新头与历史页共用的文案派生：方式标签、刷新头
// （上次刷新 · 方式 · 时间 · 成败）。纯函数（除 LS 本地化），
// 供测试钉死格式。方式原始值来自历史记录 method 字段
//（RefreshMethod.rawValue）；未知/缺失方式如实显示未知，
// 不编造方式。

enum RefreshHistoryText {
    /// 刷新方式标签；原始值未知或缺失时为「未知方式」。
    static func methodLabel(rawValue: String?) -> String {
        switch rawValue.flatMap(RefreshMethod.init(rawValue:)) {
        case .inAppManual: return LS("refresh.method.inAppManual")
        case .intentWiFi: return LS("refresh.method.intentWiFi")
        case .intentCellular: return LS("refresh.method.intentCellular")
        case .silentCellular: return LS("refresh.method.silentCellular")
        case .directLoopback: return LS("refresh.method.directLoopback")
        case .background: return LS("refresh.method.background")
        case .autoRefresh: return LS("refresh.method.autoRefresh")
        case .autoRenewSkipped: return LS("autoRenew.skipped.title")
        case .none: return LS("refresh.method.unknown")
        }
    }

    /// 记录行到期时间文案（srv 2026-12-10 19:42：记录页
    /// 详情含到期时间）；未知（客人刷新 / 旧记录）返回 nil，
    /// 行上不显示、不编造日期。
    static func expirationLine(entry: RefreshHistoryEntry) -> String? {
        guard let expirationDate = entry.expirationDate else {
            return nil
        }
        return LS("history.entry.expiry").replacingOccurrences(
            of: "%@",
            with: expirationDate.formatted(
                date: .abbreviated, time: .shortened))
    }

    /// My Apps 刷新头文案：有记录时标题「上次刷新 · 方式 · 时间」、
    /// 副标题成败 + 应用；无记录时如实显示无记录。
    static func header(
        entry: RefreshHistoryEntry?
    ) -> (title: String, subtitle: String, status: AppRefreshHeader.Status) {
        guard let entry else {
            return (
                LS("myapps.refresh.last.none"),
                LS("myapps.refresh.header.subtitle"),
                .unknown
            )
        }
        let detail = "\(methodLabel(rawValue: entry.method)) · "
            + entry.date.formatted(date: .abbreviated, time: .shortened)
        let title = LS("myapps.refresh.last.title")
            .replacingOccurrences(of: "%@", with: detail)
        // 自动续签跳过不是刷新尝试：副标题显示跳过详情，
        // 状态中性（橙点），不报成功/失败（srv 2026-12-10）。
        if entry.method == RefreshMethod.autoRenewSkipped.rawValue {
            return (
                title,
                entry.errorMessage ?? LS("autoRenew.skipped.title"),
                .unknown
            )
        }
        if entry.succeeded {
            return (
                title,
                "\(LS("myapps.refresh.last.success")) · \(entry.bundleIdentifier)",
                .success
            )
        }
        let failure = entry.errorMessage.map { " · \($0)" } ?? ""
        return (
            title,
            "\(LS("myapps.refresh.last.failed")) · \(entry.bundleIdentifier)\(failure)",
            .failure
        )
    }
}
