// AnisetteServerDisplay.swift — LiveStore P8-062
//
// 侧载页 Anisette 服务器行（My Apps「侧载安装」标题下）的纯显示解析：
// 当前生效模式 + 服务器名 + 延迟。纯函数，不发网络请求。
// 延迟复用 SettingsDetailViewModel 的测速基础设施
// （prepareAnisetteServers / measureAnisetteLatencies：并发 HEAD、
// 5 秒超时、任何 HTTP 响应都算可达，结果进 anisetteLatencies），
// 列表与延迟由界面层调用 prepareAnisetteServers() 后传入。
// 默认远程地址复用 AccountSessionService.defaultRemoteAnisetteURL()
// （Info.plist ALTAnisetteURL，缺省 https://ani.sidestore.io），
// 由调用方传入本函数的 defaultRemoteURL 参数。
// 名称绝不返回完整 URL：自建服务器地址可能含路径令牌。

import Foundation
import SideSign

/// 侧载页 Anisette 服务器行的显示状态。
public struct AnisetteServerDisplayState: Equatable, Sendable {
    public var mode: AnisetteEffectiveMode
    /// custom / defaultRemote 的服务器名；onDevice / offline 为 nil
    ///（界面用现成 mode 文案 settings.anisette.mode.ondevice /
    /// settings.anisette.mode.offline 显示模式名，不带延迟段）。
    public var name: String?
    /// nil = 不测延迟（本机 / 离线），或尚未测出（界面显示「测速中…」）。
    public var latency: AnisetteServerLatency?

    public init(
        mode: AnisetteEffectiveMode,
        name: String? = nil,
        latency: AnisetteServerLatency? = nil
    ) {
        self.mode = mode
        self.name = name
        self.latency = latency
    }
}

public enum AnisetteServerDisplay {
    public static func resolve(
        mode: AnisetteEffectiveMode,
        servers: [AnisetteServerItem],
        latencies: [String: AnisetteServerLatency],
        defaultRemoteURL: URL
    ) -> AnisetteServerDisplayState {
        switch mode {
        case .custom(let url):
            let server = matchedServer(for: url, in: servers)
            return AnisetteServerDisplayState(
                mode: mode,
                name: displayName(for: url, in: servers),
                // 延迟按列表地址原文取（测速结果就按原文地址存）；
                // 未命中列表时按 URL 的 absoluteString 取。
                latency: latencies[server?.address ?? url.absoluteString]
            )
        case .defaultRemote:
            let server = matchedServer(for: defaultRemoteURL, in: servers)
            return AnisetteServerDisplayState(
                mode: mode,
                name: displayName(for: defaultRemoteURL, in: servers),
                latency: latencies[server?.address ?? defaultRemoteURL.absoluteString]
            )
        case .onDevice, .offline:
            return AnisetteServerDisplayState(mode: mode, name: nil, latency: nil)
        }
    }

    /// 列表匹配：先按地址原文比对，再按解析后的 absoluteString 比对。
    /// 后者兜底地址里含 URL 会百分号编码的字符（如 `<token>`）导致
    /// 原文与 absoluteString 对不上的情况；真实令牌是 32 位 hex，
    /// 不受影响。匹配不到返回 nil。
    private static func matchedServer(
        for url: URL,
        in servers: [AnisetteServerItem]
    ) -> AnisetteServerItem? {
        servers.first(where: { $0.address == url.absoluteString })
            ?? servers.first(where: {
                URL(string: $0.address)?.absoluteString == url.absoluteString
            })
    }

    /// 名称解析（与设置页同一匹配，见 matchedServer）：
    /// 列表命中取 name（name 为空取 URL 的 host）；未命中取 host
    ///（host 为空才退回 absoluteString）。绝不返回完整 URL。
    private static func displayName(
        for url: URL,
        in servers: [AnisetteServerItem]
    ) -> String {
        if let server = matchedServer(for: url, in: servers),
           !server.name.isEmpty {
            return server.name
        }
        return url.host ?? url.absoluteString
    }
}
