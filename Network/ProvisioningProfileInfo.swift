// ProvisioningProfileInfo.swift — LiveStore Phase 7 Wave 4a
//
// 设备上已装描述文件的只读投影（设置 · 描述文件管理）。
// .mobileprovision 是 CMS 签名包裹的 plist：解析时在字节流里
// 定位 XML plist 段（<?xml … </plist>）再用 PropertyListSerialization
// 解码——与 base 解析 embedded.mobileprovision 的做法一致。
// 解析不出返回 nil，调用方跳过该文件，不伪造条目。

import Foundation

/// 一张已装描述文件的展示信息。
public struct ProvisioningProfileInfo: Sendable, Equatable, Identifiable {
    /// 描述文件 UUID（删除时按此 id 调 misagent_remove）。
    public var uuid: String
    public var name: String
    /// Entitlements 里的 application-identifier（含团队前缀）。
    public var applicationIdentifier: String?
    public var expirationDate: Date?
    public var creationDate: Date?

    public var id: String { uuid }

    public init(
        uuid: String,
        name: String,
        applicationIdentifier: String? = nil,
        expirationDate: Date? = nil,
        creationDate: Date? = nil
    ) {
        self.uuid = uuid
        self.name = name
        self.applicationIdentifier = applicationIdentifier
        self.expirationDate = expirationDate
        self.creationDate = creationDate
    }

    /// 是否已过期（无过期日按未过期处理，展示层如实标注未知）。
    public var isExpired: Bool {
        guard let expirationDate else { return false }
        return expirationDate <= Date()
    }

    /// 从 .mobileprovision 原始字节解析；无 plist 段或缺
    /// UUID / Name 时返回 nil。
    public static func parse(data: Data) -> ProvisioningProfileInfo? {
        guard let plistData = extractPlistData(from: data),
              let object = try? PropertyListSerialization.propertyList(
                  from: plistData, options: [], format: nil
              ),
              let dict = object as? [String: Any],
              let uuid = dict["UUID"] as? String, !uuid.isEmpty,
              let name = dict["Name"] as? String
        else {
            return nil
        }
        let entitlements = dict["Entitlements"] as? [String: Any]
        return ProvisioningProfileInfo(
            uuid: uuid,
            name: name,
            applicationIdentifier: entitlements?["application-identifier"] as? String,
            expirationDate: dict["ExpirationDate"] as? Date,
            creationDate: dict["CreationDate"] as? Date
        )
    }

    /// 定位 CMS 包裹内的 XML plist 段。
    static func extractPlistData(from data: Data) -> Data? {
        let startMarker = Data("<?xml".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let start = data.range(of: startMarker)?.lowerBound,
              let endRange = data.range(of: endMarker, in: start..<data.endIndex)
        else {
            // 本身就是裸 plist 时直接返回。
            return data
        }
        return data.subdata(in: start..<endRange.upperBound)
    }
}
