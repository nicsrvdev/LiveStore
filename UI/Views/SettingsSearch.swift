import SwiftUI

// MARK: - SettingsSearch（设置首页搜索，srv 2026-12-11 追加）
//
// 同 iOS 设置：搜索栏输入实时过滤全部设置项（13 子分类名 +
// 各详情页条目 + 权限 + 关于），中英关键词都可命中（不依赖
// 当前界面语言）；结果行显示条目名 + 路径（大类 › 子分类），
// 点按跳对应详情页并滚动定位、高亮该条目；取消恢复首页。
// 条目表与两大类映射表逐项对应：证书条目全在侧载 › 证书，
// JIT 条目全在容器 › JIT，续签通知只出现一次。诊断条目仅在
// 诊断解锁后参与搜索（与首页可见性一致）。

/// 一条可搜索的设置项。`anchor` 是详情页内高亮定位键
/// （与行上的 anchorKey 一致，通常即条目标题的文案键）；
/// 子分类本身 anchor 为 nil，点按直接进详情页不高亮。
struct SettingsSearchEntry: Identifiable, Equatable {
    enum Destination: Equatable {
        case category(CategoryDetailKind)
        case permission
        case about
        /// 首次安装引导重看（点按打开引导 sheet）。
        case onboarding
    }

    let titleKey: String
    let anchor: String?
    let destination: Destination
    let requiresDiagnostics: Bool

    init(
        titleKey: String,
        anchor: String? = nil,
        destination: Destination,
        requiresDiagnostics: Bool = false
    ) {
        self.titleKey = titleKey
        self.anchor = anchor
        self.destination = destination
        self.requiresDiagnostics = requiresDiagnostics
    }

    var id: String {
        let destinationID: String
        switch destination {
        case .category(let kind): destinationID = kind.rawValue
        case .permission: destinationID = "permission"
        case .about: destinationID = "about"
        case .onboarding: destinationID = "onboarding"
        }
        return destinationID + "|" + (anchor ?? titleKey)
    }

    /// 结果行路径文案键（大类 › 子分类）；权限 / 关于在设置首页。
    var pathTitleKeys: [String] {
        switch destination {
        case .category(let kind):
            return [kind.groupTitleKey, kind.titleKey]
        case .permission:
            return ["settings.title", "permission.section.title"]
        case .about, .onboarding:
            return ["settings.title"]
        }
    }

    func pathText(localized: (String) -> String = { LS($0) }) -> String {
        pathTitleKeys.map(localized).joined(separator: " › ")
    }
}

enum SettingsSearchCatalog {
    /// 全部条目：子分类（13 + 诊断）+ 各页条目 + 权限 + 关于。
    static let entries: [SettingsSearchEntry] = {
        var result: [SettingsSearchEntry] = CategoryDetailKind.allCases.map {
            SettingsSearchEntry(
                titleKey: $0.titleKey,
                destination: .category($0),
                requiresDiagnostics: $0 == .diag
            )
        }
        // 各详情页条目（anchor = 条目标题文案键，与行 anchorKey 对应）。
        let items: [(CategoryDetailKind, [String])] = [
            (.multi, [
                "cat.multi.multiple", "cat.multi.mode",
                "cat.multi.launch.multitask", "cat.multi.launch.maximized",
                "cat.multi.single.app.stage", "cat.multi.hide.window.bar",
                "cat.multi.auto.end.pip", "cat.multi.skip.terminated",
                "cat.multi.restart.terminated", "cat.multi.bottom.window.bar",
                "cat.multi.redirect.url", "cat.multi.dock.width",
                "cat.multi.breathing.color", "cat.multi.tutorial",
                "cat.multi.gesture.tutorial",
            ]),
            (.jit, [
                "cat.jit.tool", "cat.jit.available.tools",
                "cat.advanced.sidejitserver", "cat.jit.servers",
                "cat.dev.ignore.jit", "cat.cert.jitless.diagnose",
            ]),
            (.silent, ["cat.silent.switch.app", "cat.silent.open.links"]),
            (.appearance, [
                "cat.appearance.dynamic.colors",
                "cat.appearance.dark.mode.icon",
                "cat.appearance.icon.border",
            ]),
            (.keepalive, [
                "cat.multi.keepalive.enabled", "cat.multi.keepalive.limit",
                "cat.multi.keepalive.watchdog", "cat.multi.keepalive.log",
                "settings.custom.background.service",
                "settings.custom.background.mode",
            ]),
            (.storage, [
                "cat.storage.manage", "cat.storage.data.manage",
                "cat.storage.emulator", "cat.tech.error.log",
            ]),
            (.dev, [
                "cat.dev.load.module", "cat.dev.load.tweaks.self",
                "cat.dev.keep.selected", "cat.dev.wait.debugger",
                "cat.dev.share.private", "cat.dev.disable.watchdog",
                "cat.dev.export.dyld", "cat.dev.export.bundle",
                "cat.dev.reset.symbols", "cat.dev.show.flex",
            ]),
            (.account, [
                "cat.account.name", "cat.account.email",
                "cat.account.team.name", "cat.account.team",
                "cat.account.signin", "cat.account.signout",
                "settings.custom.keep.anisette.data",
                "settings.custom.keep.anisette.headers",
            ]),
            (.cert, [
                "cert.generate.title", "cert.import.title",
                "cert.list.refresh", "cat.cert.delete",
                "cat.account.certificates.reload", "cat.dev.export.cert",
                "cat.advanced.profiles", "cat.advanced.devportal",
                "cat.cert.no.sign.new",
                "cat.account.cert.banner",
            ]),
            (.renew, [
                "cat.renew.auto", "cat.renew.remaining.threshold",
                "cat.autorefresh.background", "cat.autorefresh.disable.idle",
                "cat.autorefresh.cellular.jump", "cat.autorefresh.siri",
                "cat.autorefresh.auto.loopback",
                "cat.autorefresh.auto.loopback.finish",
                "settings.custom.turnoff.name",
                "settings.custom.turnon.name",
                "settings.custom.loopback.on.name",
                "settings.custom.loopback.off.name",
                "settings.custom.proxy.on.name",
                "settings.shortcut.import.title",
                "settings.shortcut.import.auto",
                "settings.shortcut.import.turnoff",
                "settings.shortcut.import.turnon",
                "cat.renew.notification.enabled",
                "cat.renew.notification.mode",
                "cat.renew.notification.installSuccess",
                "cat.renew.clear.notifications", "cat.advanced.history",
            ]),
            (.connection, [
                "cat.advanced.connection", "cat.advanced.mdns",
                "cat.advanced.pairing", "cat.advanced.anisette",
                "settings.custom.local.vpn",
                "settings.custom.pairing.protocol",
                "settings.custom.backend",
            ]),
            (.cache, [
                "cat.tech.storage.browser", "cat.tech.clear.cache",
                "cat.advanced.backup",
            ]),
            (.beta, [
                "cat.beta.enabled", "cat.beta.channel.nightly",
                "cat.beta.channel.stable",
            ]),
        ]
        for (kind, keys) in items {
            result += keys.map {
                SettingsSearchEntry(
                    titleKey: $0, anchor: $0, destination: .category(kind)
                )
            }
        }
        // 证书列表（动态行，锚在证书管理区整体）。
        result.append(SettingsSearchEntry(
            titleKey: "cat.cert.list.title",
            anchor: "cat.cert.list",
            destination: .category(.cert)
        ))
        // 诊断条目（解锁后才搜得到）。
        result += ["cat.diag.dev.options", "cat.diag.experimental",
                   "settings.diag.hide"].map {
            SettingsSearchEntry(
                titleKey: $0, anchor: $0, destination: .category(.diag),
                requiresDiagnostics: true
            )
        }
        // 权限四项（设置首页权限区，点按回首页定位高亮）。
        result += [
            "permission.notifications.title",
            "permission.faceID.title",
            "permission.localNetwork.title",
            "permission.location.title",
        ].map {
            SettingsSearchEntry(
                titleKey: $0, anchor: $0, destination: .permission
            )
        }
        result.append(SettingsSearchEntry(
            titleKey: "settings.about.row", destination: .about
        ))
        // 首次安装引导重看（设置首页关于卡内行，搜「首次」命中）。
        result.append(SettingsSearchEntry(
            titleKey: "onboarding.title", destination: .onboarding
        ))
        return result
    }()

    /// 按查询过滤：条目名 / 路径的中英文任一命中即保留；
    /// 诊断条目未解锁时不出现。空查询返回空（首页显示全部分类）。
    static func filter(
        query: String,
        diagnosticsUnlocked: Bool
    ) -> [SettingsSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return entries.filter { entry in
            if entry.requiresDiagnostics, !diagnosticsUnlocked {
                return false
            }
            return matches(query: trimmed, candidates: candidates(for: entry))
        }
    }

    /// 候选匹配文本：条目名 + 路径的中英文（与界面语言无关）。
    static func candidates(for entry: SettingsSearchEntry) -> [String] {
        var result: [String] = []
        for locale in ["en", "zh-Hans"] {
            result.append(localized(entry.titleKey, locale: locale))
            result.append(entry.pathText {
                localized($0, locale: locale)
            })
        }
        return result
    }

    /// 纯匹配判定（可测）：忽略大小写、空格与间隔号后子串命中，
    /// 「续签刷新」可命中「续签 · 刷新」，英文同理。
    static func matches(query: String, candidates: [String]) -> Bool {
        let needle = normalize(query)
        guard !needle.isEmpty else { return false }
        return candidates.contains { normalize($0).contains(needle) }
    }

    static func normalize(_ text: String) -> String {
        text.lowercased()
            .filter { !$0.isWhitespace && $0 != "·" && $0 != "•" }
    }

    /// 指定语言的文案（xcstrings 编译出的 lproj）；取不到回落
    /// 当前语言，保证搜索不因语言包缺失而失效。
    static func localized(_ key: String, locale: String) -> String {
        guard let path = Bundle.main.path(
            forResource: locale, ofType: "lproj"
        ), let bundle = Bundle(path: path) else {
            return LS(key)
        }
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}
