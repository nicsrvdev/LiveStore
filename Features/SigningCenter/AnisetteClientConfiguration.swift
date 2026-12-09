// AnisetteClientConfiguration.swift — LiveStore Phase 8 P8-009
//
// Anisette 客户端配置覆盖：与 SideStore AnisetteConfigManager 同语义。
// 覆盖值存 Configuration（进备份键表），空值回落 SideSign Constants
// 默认；登录取 Anisette 数据时以覆盖构造请求头，Xcode 版本头取覆盖
// 值。Remote Server Sync 从所选服务器 GET v3/client_info 拉取配置，
// 按多别名键映射后保存为覆盖（映射表与 SideStore 一致）。

import Foundation
import SideSign

/// 一组 Anisette 客户端配置覆盖（nil / 空串 = 用默认值）。
public struct AnisetteClientConfiguration: Equatable, Sendable {
    public var clientInfo: String?
    public var userAgent: String?
    public var deviceID: String?
    public var localUserID: String?
    public var locale: String?
    public var timeZone: String?
    public var xcodeVersion: String?
    public var serialNumber: String?
    public var routingInfo: String?

    public init(
        clientInfo: String? = nil,
        userAgent: String? = nil,
        deviceID: String? = nil,
        localUserID: String? = nil,
        locale: String? = nil,
        timeZone: String? = nil,
        xcodeVersion: String? = nil,
        serialNumber: String? = nil,
        routingInfo: String? = nil
    ) {
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.deviceID = deviceID
        self.localUserID = localUserID
        self.locale = locale
        self.timeZone = timeZone
        self.xcodeVersion = xcodeVersion
        self.serialNumber = serialNumber
        self.routingInfo = routingInfo
    }

    /// 从 Configuration 读当前覆盖。
    public init(configuration: Configuration) {
        self.init(
            clientInfo: configuration.anisetteClientInfoOverride,
            userAgent: configuration.anisetteUserAgentOverride,
            deviceID: configuration.anisetteDeviceIDOverride,
            localUserID: configuration.anisetteLocalUserIDOverride,
            locale: configuration.anisetteLocaleOverride,
            timeZone: configuration.anisetteTimeZoneOverride,
            xcodeVersion: configuration.anisetteXcodeVersionOverride,
            serialNumber: configuration.anisetteSerialNumberOverride,
            routingInfo: configuration.anisetteRoutingInfoOverride
        )
    }

    /// 写回 Configuration（空串归一为 nil，恢复默认即全 nil）。
    public func apply(to configuration: Configuration) {
        func normalized(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty ?? true) ? nil : trimmed
        }
        configuration.anisetteClientInfoOverride = normalized(clientInfo)
        configuration.anisetteUserAgentOverride = normalized(userAgent)
        configuration.anisetteDeviceIDOverride = normalized(deviceID)
        configuration.anisetteLocalUserIDOverride = normalized(localUserID)
        configuration.anisetteLocaleOverride = normalized(locale)
        configuration.anisetteTimeZoneOverride = normalized(timeZone)
        configuration.anisetteXcodeVersionOverride = normalized(xcodeVersion)
        configuration.anisetteSerialNumberOverride = normalized(serialNumber)
        configuration.anisetteRoutingInfoOverride = normalized(routingInfo)
    }

    /// 是否有任一覆盖生效（UI 展示当前状态用）。
    public var hasOverrides: Bool {
        [clientInfo, userAgent, deviceID, localUserID, locale,
         timeZone, xcodeVersion, serialNumber, routingInfo]
            .contains { !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    /// 生效的 Xcode 版本头（覆盖优先，默认与 SideStore 一致）。
    public var resolvedXcodeVersion: String {
        let trimmed = xcodeVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? "26.0 (26A242)" : trimmed!
    }

    /// 构造取 Anisette 数据的请求头（与 SideStore makeRequestHeaders
    /// 同语义：clientInfo/userAgent 空回落默认，其余非空才设）。
    public func makeRequestHeaders() -> AnisetteRequestHeaders {
        AnisetteRequestHeaders().with {
            $0.clientInfo = nonEmpty(clientInfo) ?? SideSign.Constants.Anisette.defaultClientInfo
            $0.userAgent = nonEmpty(userAgent) ?? SideSign.Constants.Anisette.defaultUserAgent
            if let value = nonEmpty(localUserID) { $0.localUserID = value }
            if let value = nonEmpty(deviceID) { $0.deviceID = value }
            if let value = nonEmpty(locale) { $0.locale = value }
            if let value = nonEmpty(timeZone) { $0.timeZone = value }
            if let value = nonEmpty(serialNumber) { $0.serialNumber = value }
            if let value = nonEmpty(routingInfo) { $0.routingInfo = value }
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    /// 服务器 v3/client_info 返回的 headers 字典 → 覆盖映射
    /// （别名键与 SideStore loadServerHeadersIntoOverrides 一致；
    /// 未出现的字段保留现有覆盖，不清空）。
    public func merging(serverHeaders: [String: String]) -> AnisetteClientConfiguration {
        func value(forKeys keys: [String]) -> String? {
            for key in keys {
                if let found = serverHeaders[key], !found.isEmpty {
                    return found
                }
            }
            return nil
        }
        var result = self
        if let found = value(forKeys: ["client_info", "clientInfo", "X-Mme-Client-Info"]) {
            result.clientInfo = found
        }
        if let found = value(forKeys: ["user_agent", "userAgent", "User-Agent"]) {
            result.userAgent = found
        }
        if let found = value(forKeys: ["custom_device_id", "customDeviceID", "X-Mme-Device-Id", "deviceUniqueIdentifier"]) {
            result.deviceID = found
        }
        if let found = value(forKeys: ["custom_local_user_id", "customLocalUserID", "X-Apple-I-MD-LU", "localUserID"]) {
            result.localUserID = found
        }
        if let found = value(forKeys: ["custom_locale", "customLocale", "X-Apple-Locale", "locale"]) {
            result.locale = found
        }
        if let found = value(forKeys: ["custom_time_zone", "customTimeZone", "X-Apple-I-TimeZone", "timeZone"]) {
            result.timeZone = found
        }
        if let found = value(forKeys: ["custom_serial_number", "customSerialNumber", "X-Apple-I-SRL-NO", "serialNumber"]) {
            result.serialNumber = found
        }
        if let found = value(forKeys: ["custom_routing_info", "customRoutingInfo", "X-Apple-I-MD-RINFO", "routingInfo"]) {
            result.routingInfo = found
        }
        if let found = value(forKeys: ["custom_xcode_version", "customXcodeVersion", "X-Xcode-Version", "xcodeVersion"]) {
            result.xcodeVersion = found
        }
        return result
    }
}
