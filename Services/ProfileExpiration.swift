// ProfileExpiration.swift — 描述文件过期日口径
//
// ID 签列表的剩余天数按 provisioning profile 的
// ExpirationDate 计算（免费账号约 7 天），不是签名证书的
// 到期日（约 1 年）。此前安装管线把活动证书到期日写进
// InstalledApp.expirationDate，免费账号侧载应用因此显示
// 剩余 364 天；刷新管线一直写 profile 过期日，口径不一致。
//
// 本文件提供两处修正：
// - 安装落盘前从签名后 IPA 内的 embedded.mobileprovision
//   实读 profile 过期日（签名时门户新签发的那张）；
// - 存量错误行修正判定：已知免费团队时，过期日晚于
//   上次刷新 + 8 天的行必为证书口径旧值（免费 profile
//   最长 7 天），按上次刷新 + 7 天修正；付费团队 profile
//   可达约 1 年，不动；团队类型未知不动，不猜。
//
// D9：存量修正此前只有判定函数、未接入非宿主行读取 /
// 列表路径，非宿主侧载行仍显示 364 天。本文件提供
// 列表层可直接调用的展示入口（`displayExpiration` /
// `nonHostDisplayExpiration` / 记录版重载）；列表接线
// 点（fetchInstalledApps 等）在未分配文件，需集成方
// 把 expirationDate 改为经本入口取值并传入
// refreshedDate / isFreeTeam / isHost（见汇报跨界需求）。

import Foundation
import SideSign

/// 描述文件过期日的提取与存量修正判定。
public enum ProfileExpiration {

    /// 免费团队 profile 的最长有效期（天）。
    public static let freeProfileLifetimeDays = 7

    /// 从签名后 IPA 实读主应用 embedded.mobileprovision 的
    /// ExpirationDate；包内无 profile / 解析不出时返回 nil
    /// （调用方落盘未知天数，刷新时再补，绝不回退证书到期日）。
    ///
    /// 只认 `Payload/<App>.app/embedded.mobileprovision`
    /// （主应用那张），不取 PlugIns 扩展的。
    public static func expirationDate(inSignedIPAAt ipaURL: URL) -> Date? {
        guard let reader = try? Archive.Reader.open(at: ipaURL),
              let entries = try? reader.entries(),
              entries.contains(where: { isMainAppProfileEntry($0.filename) })
        else {
            return nil
        }
        do {
            try reader.goToFirstFile()
            while true {
                let filename = try reader.currentFilename()
                if isMainAppProfileEntry(filename) {
                    let data = try reader.readCurrentFile()
                    return ProvisioningProfileInfo.parse(data: data)?.expirationDate
                }
                guard reader.goToNextFile() else { return nil }
            }
        } catch {
            return nil
        }
    }

    /// 条目路径是否为 Payload 主应用的 embedded.mobileprovision。
    static func isMainAppProfileEntry(_ filename: String) -> Bool {
        let components = filename.split(separator: "/").map(String.init)
        return components.count == 3
            && components[0] == "Payload"
            && components[1].hasSuffix(".app")
            && components[2] == "embedded.mobileprovision"
    }

    /// 存量行过期日修正：返回修正值，nil 表示无需修正。
    ///
    /// - isFreeTeam 为 true 且 expiration 晚于 refreshedDate
    ///   + 8 天（7 天上限 + 1 天签发/落盘时差容差）：旧值必为
    ///   证书到期日，修正为 refreshedDate + 7 天。profile 在
    ///   签名时签发、refreshedDate 为安装/刷新落盘时刻，
    ///   两者相差分钟级，天数显示一致。
    /// - 其余情况（付费 / 未知团队、已是 profile 口径、
    ///   无过期日）返回 nil，不动存量。
    public static func correctedLegacyExpiration(
        expiration: Date?,
        refreshedDate: Date,
        isFreeTeam: Bool?
    ) -> Date? {
        guard isFreeTeam == true, let expiration else { return nil }
        let day: TimeInterval = 24 * 3600
        let threshold = refreshedDate.addingTimeInterval(
            Double(freeProfileLifetimeDays + 1) * day
        )
        guard expiration > threshold else { return nil }
        return refreshedDate.addingTimeInterval(
            Double(freeProfileLifetimeDays) * day
        )
    }

    /// 列表展示过期日（D9 入口）：存量证书口径旧值修正
    /// 后展示，无需修正时原样返回（含 nil 未知）。
    /// 列表 / 倒计时 / 到期警告等一切按行过期日展示的
    /// 路径都应经此取值，不要直读落盘 expirationDate，
    /// 否则非宿主存量行继续显示约 364 天。
    public static func displayExpiration(
        expiration: Date?,
        refreshedDate: Date,
        isFreeTeam: Bool?
    ) -> Date? {
        correctedLegacyExpiration(
            expiration: expiration,
            refreshedDate: refreshedDate,
            isFreeTeam: isFreeTeam
        ) ?? expiration
    }

    /// 非宿主行展示过期日（D9）：宿主自条目有 embedded
    /// 同步纠正路径（HostSelfEntry.expirationToSync，
    /// 只进不退 + 窗口纠正），不在此二次修正，避免与
    /// 宿主口径打架；非宿主行走存量修正。
    public static func nonHostDisplayExpiration(
        expiration: Date?,
        refreshedDate: Date,
        isFreeTeam: Bool?,
        isHost: Bool
    ) -> Date? {
        guard !isHost else { return expiration }
        return displayExpiration(
            expiration: expiration,
            refreshedDate: refreshedDate,
            isFreeTeam: isFreeTeam
        )
    }

    /// 记录版入口：列表层拿到 `InstalledAppRecord` 后
    /// 直接调用；isHost 由调用方按宿主 Bundle ID 判定
    /// （HostSelfEntry.isHost），isFreeTeam 由账号层
    /// 团队类型提供（未知传 nil，不猜、不修正）。
    public static func displayExpiration(
        for record: InstalledAppRecord,
        isHost: Bool,
        isFreeTeam: Bool?
    ) -> Date? {
        nonHostDisplayExpiration(
            expiration: record.expirationDate,
            refreshedDate: record.refreshedDate,
            isFreeTeam: isFreeTeam,
            isHost: isHost
        )
    }
}
