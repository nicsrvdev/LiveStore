// KeychainAccessGroups.swift — LiveStore Phase 8 (P8-021)
//
// Keychain 访问组的唯一事实来源。P8-021 根因：证书导入时
// KeychainCertificateStore 不设 kSecAttrAccessGroup，条目落入
// entitlements keychain-access-groups 的首项
// `<TEAM>.com.nicsrvdev.livestore.shared`（客人钥匙串隔离用的共享组），
// 而 LCSharedUtils.certificatePassword 显式查
// `<TEAM>.com.livestore.app`——主 App 的 entitlements 里根本没有这个组
// （查询直接 errSecMissingEntitlement），LiveProcess 有这个组但条目不在
// 那里。于是已导入活动证书仍被判定「未设置 JITLess」，客人窗口报
// 「JITLess mode is required since iOS 26…」。
//
// 约定（写读必须一致，改这里须同步改下面三处）：
// - 证书 P12 + 密码：规范组 `<TEAM>.com.livestore.app`。主 App 与
//   LiveProcess 的 entitlements 都含此组（P8-021 起主 App 补上），
//   客人 SecItem 重定向只用 shared / shared.N，永不指向此组。
// - 宿主私有条目（账号会话、钥匙串组注册表 HMAC 密钥）：规范组
//   `<TEAM>.com.nicsrvdev.livestore`，只有主 App entitlements 含此组，
//   LiveProcess / 客人重定向都够不到。
// - 历史条目（P8-021 前无组写入）落在首项 shared 组：读取时先查规范组，
//   未命中再无组全查（覆盖全部已授权组），命中后迁移到规范组并删除
//   shared 组副本——存量数据自愈，不要求重新导入 / 重新登录。
// - ObjC 侧镜像：Runtime/LaunchCore/LCSharedUtils.m 的
//   certificatePassword 与 Runtime/LaunchCore/Tweaks/SecItem.m 的
//   宿主私有 service 名单。改 service 名 / 组后缀时三处一起改，
//   validate.py 应有对应检查（见 P8-021 汇报）。

import Foundation

/// Keychain 访问组后缀与组名拼装（纯函数，可测）。
public enum KeychainAccessGroups {

    /// 证书条目规范组后缀（主 App + LiveProcess 均授权）。
    public static let certificateGroupSuffix = "com.livestore.app"
    /// 宿主私有条目规范组后缀（仅主 App 授权）。
    public static let hostPrivateGroupSuffix = "com.nicsrvdev.livestore"
    /// 历史无组写入的落点后缀（entitlements 首项，客人隔离共享组）。
    public static let legacySharedGroupSuffix = "com.nicsrvdev.livestore.shared"

    /// 证书 P12 条目 service 名。
    public static let certificateService = "com.livestore.certificates"
    /// 证书密码条目 service 名。
    public static let certificatePasswordService = "com.livestore.certificate-passwords"
    /// 账号会话条目 service 名。
    public static let accountSessionService = "com.livestore.account-session"
    /// 钥匙串组注册表 HMAC 密钥 service 名。
    public static let keychainGroupRegistryService = "com.livestore.app.keychain-group-registry"

    /// 宿主私有 service 名单：客人进程内 SecItem 重定向对这些 service
    /// 直接报 item-not-found，客人读不到、也写不进去（SecItem.m 镜像）。
    public static let hostPrivateServices: [String] = [
        certificateService,
        certificatePasswordService,
        accountSessionService,
        keychainGroupRegistryService,
    ]

    /// 拼完整访问组名；team ID 缺失 / 为空时返回 nil（调用方回落无组
    /// 查询，即未签名模拟器 / 测试宿主的历史行为）。
    public static func group(teamIdentifier: String?, suffix: String) -> String? {
        guard let teamIdentifier, !teamIdentifier.isEmpty else { return nil }
        return "\(teamIdentifier).\(suffix)"
    }

    /// 证书条目规范组。
    public static func certificateGroup(teamIdentifier: String?) -> String? {
        group(teamIdentifier: teamIdentifier, suffix: certificateGroupSuffix)
    }

    /// 宿主私有条目规范组。
    public static func hostPrivateGroup(teamIdentifier: String?) -> String? {
        group(teamIdentifier: teamIdentifier, suffix: hostPrivateGroupSuffix)
    }

    /// 历史条目所在的 shared 组。
    public static func legacySharedGroup(teamIdentifier: String?) -> String? {
        group(teamIdentifier: teamIdentifier, suffix: legacySharedGroupSuffix)
    }

    /// 条目命中组与规范组不一致时需要迁移（自愈）；任一未知时不迁移
    /// （无组查询命中但读不到组名、或 team ID 未知时保持原地可读）。
    public static func shouldMigrate(foundGroup: String?, canonicalGroup: String?) -> Bool {
        guard let foundGroup, let canonicalGroup else { return false }
        return foundGroup != canonicalGroup
    }
}

/// JITLess 是否已设置的判定（纯函数，ObjC 侧 certificatePassword 镜像）。
public enum JITLessCertificatePresence: Equatable, Sendable {
    /// 密码条目可读：JITLess 已设置，密码值可用。
    case passwordItem
    /// 密码条目缺失但证书条目在：仍视为已设置（客人可启动），
    /// 真正签名时由签名链路报密码缺失，不在这里误报「未导入」。
    case certificateItemOnly
    /// 两者皆无：未设置 JITLess。
    case none

    public static func decide(
        passwordItemFound: Bool,
        certificateItemFound: Bool
    ) -> JITLessCertificatePresence {
        if passwordItemFound { return .passwordItem }
        if certificateItemFound { return .certificateItemOnly }
        return .none
    }

    /// 是否视为 JITLess 已设置。
    public var isConfigured: Bool { self != .none }
}
