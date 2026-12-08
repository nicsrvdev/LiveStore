// GuestAppFiles.swift — LiveStore Phase 7 Wave 3
//
// 客人应用 bundle 的文件级操作：图标读取、LCAppInfo.plist
// 显隐同步、bundle 删除。首页列表以数据库记录为准（显隐字段
// 在模型 v3），但扇形 / dock 读的是 bundle 扫描结果
// （`GuestAppRecord.scanAll`，显隐在 LCAppInfo.plist 的
// `isHidden`），两处必须同步，否则首页隐藏了扇形里还看得见。
//
// 图标来源（与 base `LCAppInfo.iconIsDarkIcon` 的缓存文件及
// `IPAServiceImpl.findIconData` 同口径）：先 bundle 内
// `LCAppIconLight.png` 缓存，再 Info.plist
// `CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconFiles` 逐名
// 尝试（含 @2x/@3x），最后包根目录最大的 `AppIcon*.png`。
// 图标只在 Assets.car 里的应用读不到文件，返回 nil，列表
// 显示占位——不伪造图标。

import Foundation

public enum GuestAppFiles {

    /// 两个客人 bundle 根目录（沙盒 + App Group）。
    public static func bundleRoots(paths: RuntimePaths) -> [URL] {
        [paths.bundlePath, paths.lcGroupBundlePath]
    }

    /// 按 Bundle ID 找客人 bundle（扫描两个根目录，读
    /// LCAppInfo.plist / Info.plist 的 Bundle ID 匹配，
    /// 与 `GuestAppRecord.load` 同口径）。找不到返回 nil。
    public static func guestBundleURL(
        bundleID: String,
        paths: RuntimePaths = .standard
    ) -> URL? {
        GuestAppRecord.scanAll(paths: paths)
            .first { $0.id == bundleID }?
            .bundlePath
    }

    /// 读一个客人 bundle 的图标数据；无可读图标文件时 nil。
    public static func iconData(bundlePath: URL) -> Data? {
        let cached = bundlePath.appendingPathComponent("LCAppIconLight.png")
        if let data = try? Data(contentsOf: cached), !data.isEmpty {
            return data
        }
        if let infoPlist = NSDictionary(
            contentsOf: bundlePath.appendingPathComponent("Info.plist")
        ) as? [String: Any],
           let icons = infoPlist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            for base in files {
                for suffix in ["@3x", "@2x", ""] {
                    let url = bundlePath.appendingPathComponent(base + suffix + ".png")
                    if let data = try? Data(contentsOf: url), !data.isEmpty {
                        return data
                    }
                }
                let url = bundlePath.appendingPathComponent(base)
                if let data = try? Data(contentsOf: url), !data.isEmpty {
                    return data
                }
            }
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: bundlePath, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return nil }
        var bestURL: URL?
        var bestSize = 0
        for url in contents where url.lastPathComponent.hasPrefix("AppIcon")
            && url.pathExtension.lowercased() == "png" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if bestURL == nil || size > bestSize {
                bestURL = url
                bestSize = size
            }
        }
        guard let bestURL else { return nil }
        return try? Data(contentsOf: bestURL)
    }

    /// 全部客人 bundle 的图标（Bundle ID → 图标数据），供首页
    /// 一次扫描 enrich 列表；无图标的应用不在字典里。
    public static func guestIcons(
        paths: RuntimePaths = .standard
    ) -> [String: Data] {
        var icons: [String: Data] = [:]
        for record in GuestAppRecord.scanAll(paths: paths) {
            if icons[record.id] == nil, let data = iconData(bundlePath: record.bundlePath) {
                icons[record.id] = data
            }
        }
        return icons
    }

    /// 全部客人 bundle 的 plist 显隐（Bundle ID → isHidden），
    /// 供首页与数据库显隐合并（任一为隐藏即隐藏）。
    public static func guestHiddenStates(
        paths: RuntimePaths = .standard
    ) -> [String: Bool] {
        var states: [String: Bool] = [:]
        for record in GuestAppRecord.scanAll(paths: paths) {
            states[record.id] = (states[record.id] ?? false) || record.isHidden
        }
        return states
    }

    /// 把显隐同步写进客人 bundle 的 LCAppInfo.plist
    ///（`isHidden` 键，与 base 同名）。bundle 不存在时返回
    /// false；plist 不存在时新建只含该键的 plist（其余键
    /// 缺省与 `GuestAppRecord.load` 的缺省一致）。
    @discardableResult
    public static func setGuestHidden(
        bundleID: String,
        hidden: Bool,
        paths: RuntimePaths = .standard
    ) throws -> Bool {
        guard let bundlePath = guestBundleURL(bundleID: bundleID, paths: paths) else {
            return false
        }
        let plistURL = bundlePath.appendingPathComponent("LCAppInfo.plist")
        var info = (NSDictionary(contentsOf: plistURL) as? [String: Any]) ?? [:]
        info["isHidden"] = hidden
        let data = try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0
        )
        try data.write(to: plistURL, options: .atomic)
        return true
    }

    /// 删除客人 bundle（两个根目录下同 Bundle ID 的全部
    /// bundle）。只删 bundle 本体，不删容器数据——与 base
    /// 删除应用保留数据的口径一致，数据清理属存储管理。
    /// 返回实际删除的 bundle 数。
    @discardableResult
    public static func deleteGuestBundles(
        bundleID: String,
        paths: RuntimePaths = .standard
    ) throws -> Int {
        var removed = 0
        for record in GuestAppRecord.scanAll(paths: paths) where record.id == bundleID {
            try FileManager.default.removeItem(at: record.bundlePath)
            removed += 1
        }
        return removed
    }
}
