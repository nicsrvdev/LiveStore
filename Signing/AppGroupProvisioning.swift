// AppGroupProvisioning.swift — App Group / Features 门户分配规划（纯逻辑）
//
// 背景：宿主 entitlements 声明裸 group
// `group.com.nicsrvdev.livestore`（Resources/
// LiveStore.entitlements 的 `$(APP_GROUP_LIVESTORE)` 展开值），
// Configuration 期望重签形态
// `group.com.nicsrvdev.livestore.<TEAMID>`。但此前 provisioning
// 从不调用门户 App Group API（SideSign 的 fetchAppGroups /
// addAppGroup / assignAppGroups 零调用），下载的 profile 不含
// `com.apple.security.application-groups`，签名器只保留
// profile 里有的 entitlements 键，于是宿主签名无 group，
// 容器内客人继承宿主进程权限时弹 GestaltX。本文件是补齐
// 分配前的纯规划：declared groups + teamID → adjusted 列表，
// 口径对齐原版 SideStore
// `FetchProvisioningProfilesOperation.updateAppGroups`
// （adjusted = group + "." + teamID，fetch 已有、缺失新建、
// assign 到 App ID，然后才 download profile）；门户调用与
// 日志在 SideSignAdapterImpl，本文件不做 I/O、不抛错。
//
// 同理 App ID features（capabilities）此前从不
// updateAppID，连原版 mandatory 的 appGroups feature
// 都没开。本文件后半是 features 规划，口径对齐原版
// `updateFeatures`：声明 entitlements 映射到 feature、
// 按团队类型 allowedFeatures 过滤（免费只有 appGroups /
// interAppAudio，付费另加 push / associatedDomains /
// increasedMemoryLimit 等）、mandatory appGroups 恒开、
// 与门户当前值比对决定是否需要 update。无 feature
// 映射的 entitlement（healthkit、keychain-access-groups、
// get-task-allow 等）门户 updateAppID 无从开启，规划里
// 单列 unmapped 供日志判别，不硬开。

import Foundation
import SideSign

/// App Group 分配规划（纯逻辑，可单测）。
public enum AppGroupProvisioningPlanner {

    /// 宿主原始 Bundle ID。重签形态为此值 + "." + 团队 ID
    /// （与 SelfInstallDetection 的口径一致：相等或恰多一个
    /// 团队后缀组件；扩展 ID 如 `.widget` / `.<TEAMID>.widget`
    /// 不是宿主）。
    public static let hostBundleIdentifier = "com.livestore.app"

    /// 宿主裸 App Group（entitlements 声明值）。与
    /// Configuration 的解析基准同源引用，不另抄字面量，
    /// 避免两处漂移；本文件不改 Configuration。
    public static var hostBaseAppGroupIdentifier: String {
        Configuration.baseAppGroupIdentifier
    }

    /// entitlements 里 application-groups 的键。
    public static let applicationGroupsEntitlementKey =
        "com.apple.security.application-groups"

    /// 一次分配的规划结果。
    public struct Plan: Equatable, Sendable {
        /// 目标 Bundle ID（原样保留调用方传入值，供日志）。
        public var bundleIdentifier: String
        /// 是否宿主自身（原始 ID 或重签形态）。
        public var isHost: Bool
        /// 调用方给的声明 groups（原样，含空串 / 占位符，
        /// 供日志判别）。
        public var declaredGroups: [String]
        /// 调整后要分配到门户的 groups：去空白、去重
        /// （大小写不敏感，保留首次出现形态与顺序）、
        /// 补 `.<TEAMID>` 后缀（已带不重复加）；宿主恒含
        /// 裸 group 的调整形。为空表示无须任何门户调用。
        public var adjustedGroups: [String]
        /// 因含 `$(...)` 构建占位符被跳过的声明值（标记
        /// 出来供日志警告，不静默吞、不拿去门户新建）。
        public var skippedPlaceholders: [String]
        /// 宿主预期 group 的调整形（非宿主为 nil）；下载
        /// profile 后校验 application-groups 是否含它。
        public var expectedHostGroup: String?

        public init(
            bundleIdentifier: String,
            isHost: Bool,
            declaredGroups: [String],
            adjustedGroups: [String],
            skippedPlaceholders: [String],
            expectedHostGroup: String?
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.isHost = isHost
            self.declaredGroups = declaredGroups
            self.adjustedGroups = adjustedGroups
            self.skippedPlaceholders = skippedPlaceholders
            self.expectedHostGroup = expectedHostGroup
        }
    }

    /// Bundle ID 是否为宿主自身：原始 ID
    /// `com.livestore.app` 或其重签形态
    /// `com.livestore.app.<TEAMID>`（大小写不敏感）。
    /// 团队 ID 为空时只认原始 ID，不猜后缀形态——
    /// `.widget` 等扩展后缀绝不误判为宿主。
    public static func isHostBundleIdentifier(
        _ bundleIdentifier: String,
        teamIdentifier: String
    ) -> Bool {
        let candidate = bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let host = hostBundleIdentifier.lowercased()
        if candidate == host {
            return true
        }
        let team = teamIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !team.isEmpty else { return false }
        return candidate == host + "." + team
    }

    /// 从 entitlements 字典读声明的 application-groups。
    ///
    /// 值形态按 plist 实际产出宽容读取：字符串数组为主，
    /// 混入非字符串元素时只取字符串（不整组丢弃）；单个
    /// 字符串按单元素处理；键缺失 / 其他类型返回空数组
    /// （无声明，不猜）。
    public static func declaredGroups(
        entitlements: [String: any Sendable]
    ) -> [String] {
        stringList(entitlements[applicationGroupsEntitlementKey]) ?? []
    }

    /// 从 profile entitlements 读 application-groups，
    /// 区分「键缺失」与「键在但为空」：缺失返回 nil，
    /// 在但为空 / 类型不对返回空数组。下载后校验日志
    /// 靠此判别 profile 到底带没带 group。
    public static func profileApplicationGroups(
        entitlements: [String: any Sendable]
    ) -> [String]? {
        stringListEntitlement(
            applicationGroupsEntitlementKey,
            entitlements: entitlements
        )
    }

    /// 任意字符串列表型 entitlement 的判别读取：
    /// 键缺失返回 nil，键在但为空 / 类型不对返回
    /// 空数组（keychain-access-groups 等同口径）。
    public static func stringListEntitlement(
        _ key: String,
        entitlements: [String: any Sendable]
    ) -> [String]? {
        guard let raw = entitlements[key] else {
            return nil
        }
        return stringList(raw) ?? []
    }

    /// 单个声明 group 的调整形：去空白后补 `.<TEAMID>`
    /// 后缀；已带该后缀（大小写不敏感）原样保留，不重复
    /// 追加。空串 / 纯空白 / 含 `$(...)` 占位符返回 nil
    /// （调用方区分标记）。团队 ID 为空时不拼后缀
    /// （避免尾随点号的假 group；门户路径团队恒非空，
    /// 此为纯逻辑兜底）。
    public static func adjustedGroupIdentifier(
        _ declaredGroup: String,
        teamIdentifier: String
    ) -> String? {
        let group = declaredGroup
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !group.isEmpty, !containsPlaceholder(group) else {
            return nil
        }
        let team = teamIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !team.isEmpty else { return group }
        let suffix = "." + team
        if group.lowercased().hasSuffix(suffix.lowercased()) {
            return group
        }
        return group + suffix
    }

    /// 声明值是否含未展开的构建占位符 `$(...)`
    /// （如 `$(APP_GROUP_LIVESTORE)` 出现在未展开的
    /// entitlements 里）。占位符不是真实 group，绝不
    /// 拿去门户新建。
    public static func containsPlaceholder(_ group: String) -> Bool {
        group.contains("$(")
    }

    /// 整批规划：declared groups + teamID → adjusted 列表。
    ///
    /// - 空串 / 纯空白声明跳过；含 `$(...)` 占位符的
    ///   跳过并记入 `skippedPlaceholders`（去重、保留
    ///   首次形态）。
    /// - adjusted 去重大小写不敏感、保留首次出现顺序
    ///   与形态（裸值与已带后缀形调整后相同只留一份）。
    /// - 宿主（原始或重签 ID）恒确保裸 group
    ///   `group.com.nicsrvdev.livestore` 的调整形在列：
    ///   声明缺失、或声明只有占位符被跳过时补上——
    ///   宿主无 group 正是本次要修的故障，不能因包内
    ///   entitlements 读不到就放弃分配。
    public static func plan(
        bundleIdentifier: String,
        declaredGroups: [String],
        teamIdentifier: String
    ) -> Plan {
        let isHost = isHostBundleIdentifier(
            bundleIdentifier, teamIdentifier: teamIdentifier
        )
        var adjusted: [String] = []
        var seenAdjusted: Set<String> = []
        var skipped: [String] = []
        var seenSkipped: Set<String> = []
        for declared in declaredGroups {
            let trimmed = declared
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }
            if containsPlaceholder(trimmed) {
                if seenSkipped.insert(trimmed.lowercased()).inserted {
                    skipped.append(trimmed)
                }
                continue
            }
            guard let value = adjustedGroupIdentifier(
                trimmed, teamIdentifier: teamIdentifier
            ) else {
                continue
            }
            if seenAdjusted.insert(value.lowercased()).inserted {
                adjusted.append(value)
            }
        }
        var expectedHostGroup: String?
        if isHost {
            // 裸 group 本身无占位符、非空，调整形恒有值。
            let hostGroup = adjustedGroupIdentifier(
                hostBaseAppGroupIdentifier,
                teamIdentifier: teamIdentifier
            )
            expectedHostGroup = hostGroup
            if let hostGroup,
               seenAdjusted.insert(hostGroup.lowercased()).inserted {
                adjusted.append(hostGroup)
            }
        }
        return Plan(
            bundleIdentifier: bundleIdentifier,
            isHost: isHost,
            declaredGroups: declaredGroups,
            adjustedGroups: adjusted,
            skippedPlaceholders: skipped,
            expectedHostGroup: expectedHostGroup
        )
    }

    /// 规划的 adjusted groups 里 profile 未覆盖的那些
    /// （大小写不敏感比对，保留规划顺序）。profile 的
    /// application-groups 缺失（nil）与为空同等对待：
    /// 全部 adjusted 都算未覆盖。内嵌 profile 快捷路径
    /// 靠此判别「团队对、未过期，但 group 没分配」——
    /// 那种 profile 签下去宿主 entitled 恒空，客人继承
    /// 宿主进程权限必弹 GestaltX，且每次重签都复用同一
    /// 份内嵌 profile、永远自愈不了。
    public static func missingAdjustedGroups(
        adjustedGroups: [String],
        profileGroups: [String]?
    ) -> [String] {
        let present = Set(
            (profileGroups ?? []).map { $0.lowercased() }
        )
        return adjustedGroups.filter {
            !present.contains($0.lowercased())
        }
    }

    /// 签名产物 entitled 判别：签名 entitlements 里的
    /// application-groups 是否含预期 group。
    public enum SignedEntitlementVerdict: Equatable, Sendable {
        /// 签名里有预期 group（大小写不敏感）。
        case entitled
        /// 签名 entitlements 可读但不含预期 group
        /// （含键缺失的空列表）：装下去宿主无 group。
        case missing
        /// 签名 entitlements 读不到（无 entitlements
        /// blob / 解析失败）：无法判别，不冒充 missing
        /// 拦截安装，只记日志。
        case unreadable
    }

    /// - Parameters:
    ///   - expectedGroup: 预期 group 的 adjusted 形。
    ///   - signedGroups: 签名 entitlements 实读的
    ///     application-groups；nil 表示读不到。
    public static func signedEntitlementVerdict(
        expectedGroup: String,
        signedGroups: [String]?
    ) -> SignedEntitlementVerdict {
        guard let signedGroups else { return .unreadable }
        return signedGroups.contains {
            $0.lowercased() == expectedGroup.lowercased()
        } ? .entitled : .missing
    }

    /// 门户新建 App Group 的 name：只许字母、数字、空格。
    /// 口径对齐原版（`"SideStore " + identifier` 点换
    /// 空格），此处前缀 LiveStore，清洗复用 App ID name
    /// 同一清洗器（点号 / 连字符等折叠为空格、截断
    /// 50 字），保证非空。
    public static func portalGroupName(
        forAdjustedGroupIdentifier identifier: String
    ) -> String {
        AppIDNameSanitizer.sanitizedName(
            name: "LiveStore " + identifier,
            bundleIdentifier: identifier
        )
    }

    /// plist 值 → 字符串列表；无法识别的形态返回 nil。
    private static func stringList(_ raw: (any Sendable)?) -> [String]? {
        switch raw {
        case let list as [String]:
            return list
        case let list as [any Sendable]:
            return list.compactMap { $0 as? String }
        case let single as String:
            return [single]
        default:
            return nil
        }
    }
}

/// App ID features（capabilities）更新规划（纯逻辑）。
///
/// 对齐原版 SideStore `updateFeatures`：
/// - 声明 entitlements 逐键映射 feature
///   （`Feature(entitlement:)`），无映射的键
///   （healthkit / healthkit.access /
///   healthkit.background-delivery、keychain-access-groups、
///   get-task-allow、application-identifier、
///   team-identifier 等）updateAppID 无从开启，记入
///   `unmappedEntitlementKeys` 供日志判别——其中
///   healthkit 免费团队本就拿不到（不在
///   `Entitlement.freeEntitlements`），付费团队原版
///   同样不经此 API 开启。
/// - 映射到的 feature 按团队类型 allowedFeatures
///   过滤：免费只有 appGroups / interAppAudio；付费
///   另加 gameCenter / inAppPurchase / push /
///   associatedDomains / dataProtection / siri /
///   applePay / vpn / networkExtensions / multipath /
///   hotspot / nfc / classKit / autoFillCredentialProvider /
///   accessWiFiInformation /
///   wirelessAccessoryConfiguration /
///   increasedMemoryLimit / extendedVirtualAddressing /
///   increasedDebuggingMemoryLimit。不在 allowed 里
///   且声明为开的记入 `droppedFeatures`，不硬开
///   免得门户拒绝整批（如免费团队的
///   increased-memory-limit feature）。
/// - mandatory appGroups 恒开（原版
///   `AppConstants.mandatoryFeatures`），哪怕声明里
///   没有 application-groups。
/// - 与门户当前 features 比对：全等则 `needsUpdate`
///   为 false，不发 updateAppID 请求。
///
/// 与原版的两处有意偏差：
/// - 团队类型未知时原版抛错整批失败；此处按免费
///   allowed 集保守规划（appGroups / interAppAudio
///   免费付费都允许，不会硬开付费 feature），并以
///   `usedFreeFallbackForUnknownTeam` 标记供日志。
/// - 声明值为空数组时按「关」处理（原版表达式
///   对空数组实际落到 true，疑似笔误）；声明为
///   关且不在 allowed 里的 feature 不记 dropped
///   （没开成不算损失）。
public enum AppFeatureProvisioningPlanner {

    /// 恒开的 mandatory features（原版同口径）。
    public static let mandatoryFeatures: [SideSign.Feature] = [
        .appGroups
    ]

    /// 刷新路径宿主 target 的 feature 相关声明。
    ///
    /// 刷新 targets 无 entitlements 信息，但宿主声明
    /// 是已知的：Resources/LiveStore.entitlements 里
    /// 能映射到 feature 的只有 application-groups 与
    /// increased-memory-limit（healthkit 系列无映射、
    /// keychain / get-task-allow / application-identifier /
    /// team-identifier 无 feature）。宿主 entitlements
    /// 若新增可映射键（如 inter-app-audio），此处须
    /// 同步；安装路径读包内真实 entitlements，不受
    /// 此表影响。
    public static var hostFeatureEntitlements: [String: any Sendable] {
        [
            AppGroupProvisioningPlanner
                .applicationGroupsEntitlementKey: [
                    AppGroupProvisioningPlanner
                        .hostBaseAppGroupIdentifier
                ],
            SideSign.Entitlement.increasedMemoryLimit.rawValue: true,
        ]
    }

    /// 一次 features 更新的规划结果。
    public struct Plan: Equatable, Sendable {
        /// 要写回门户的 features（feature → "true"/"false"）。
        public var targetFeatures: [SideSign.Feature: String]
        /// 声明为开但团队类型不允许、被丢弃的 features
        /// （按 rawValue 排序，供日志）。
        public var droppedFeatures: [SideSign.Feature]
        /// 无 feature 映射的声明 entitlement 键
        /// （排序，供日志判别）。
        public var unmappedEntitlementKeys: [String]
        /// 与门户当前值比对后是否需要发 updateAppID。
        public var needsUpdate: Bool
        /// 团队类型未知、按免费 allowed 集保守规划。
        public var usedFreeFallbackForUnknownTeam: Bool

        public init(
            targetFeatures: [SideSign.Feature: String],
            droppedFeatures: [SideSign.Feature],
            unmappedEntitlementKeys: [String],
            needsUpdate: Bool,
            usedFreeFallbackForUnknownTeam: Bool
        ) {
            self.targetFeatures = targetFeatures
            self.droppedFeatures = droppedFeatures
            self.unmappedEntitlementKeys = unmappedEntitlementKeys
            self.needsUpdate = needsUpdate
            self.usedFreeFallbackForUnknownTeam =
                usedFreeFallbackForUnknownTeam
        }
    }

    /// 规划一次 features 更新。
    ///
    /// - Parameters:
    ///   - entitlements: 声明 entitlements（安装路径为
    ///     包内真实声明；刷新路径宿主传
    ///     `hostFeatureEntitlements`，其余 target 传
    ///     空字典表示未知）。
    ///   - teamType: 门户团队类型，决定 allowed 集。
    ///   - currentFeatures: 门户上 App ID 当前 features
    ///     （fetchAppIDs 返回值），比对与合并用。
    ///   - mergeCurrentFeatures: true 时 target 以当前
    ///     值为底合并（刷新路径：声明未知 / 不全，
    ///     只确保 mandatory 与已知声明，不把门户上
    ///     已开的 feature 因缺席写掉——原版刷新无
    ///     entitlements 时整步跳过正是怕这个；合并
    ///     后仍可安全补开 mandatory）。false 时
    ///     target 只含声明映射 + mandatory（安装
    ///     路径，声明完整，与原版一致）。
    public static func plan(
        entitlements: [String: any Sendable],
        teamType: SideSign.TeamType,
        currentFeatures: [SideSign.Feature: String],
        mergeCurrentFeatures: Bool
    ) -> Plan {
        let allowed = teamType.allowedFeatures
            ?? SideSign.Feature.freeFeatures
        var computed: [SideSign.Feature: String] = [:]
        var dropped: Set<SideSign.Feature> = []
        var unmapped: [String] = []
        // 键排序遍历，保证 dropped / unmapped 与日志
        // 顺序确定（字典遍历序不稳定）。
        for key in entitlements.keys.sorted() {
            guard let value = entitlements[key] else { continue }
            guard let feature = SideSign.Feature(
                entitlement: SideSign.Entitlement(rawValue: key)
            ) else {
                unmapped.append(key)
                continue
            }
            let isEnabled = entitlementIsEnabled(value)
            if allowed.contains(feature) {
                computed[feature] = isEnabled ? "true" : "false"
            } else if isEnabled {
                dropped.insert(feature)
            }
        }
        for feature in mandatoryFeatures {
            if allowed.contains(feature) {
                computed[feature] = "true"
            } else {
                dropped.insert(feature)
            }
        }
        var target = mergeCurrentFeatures ? currentFeatures : [:]
        for (feature, value) in computed {
            target[feature] = value
        }
        // 比对口径与原版一致：当前缺席按 "false"。
        let needsUpdate = target.contains { feature, value in
            (currentFeatures[feature] ?? "false") != value
        }
        return Plan(
            targetFeatures: target,
            droppedFeatures: dropped.sorted {
                $0.rawValue < $1.rawValue
            },
            unmappedEntitlementKeys: unmapped,
            needsUpdate: needsUpdate,
            usedFreeFallbackForUnknownTeam:
                teamType.allowedFeatures == nil
        )
    }

    /// 声明值是否表示开启：布尔按原值；数组非空为
    /// 开、空为关；其余形态（字符串 / 字典 / 数字）
    /// 键存在即视为声明开启（如 aps-environment
    /// 的 "development"）。
    static func entitlementIsEnabled(_ value: any Sendable) -> Bool {
        if let bool = value as? Bool {
            return bool
        }
        if let list = value as? [String] {
            return !list.isEmpty
        }
        if let list = value as? [any Sendable] {
            return !list.isEmpty
        }
        return true
    }
}
