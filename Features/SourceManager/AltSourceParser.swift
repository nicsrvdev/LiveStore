// AltSourceParser.swift — LiveStore Phase 7 Wave 4b（P1 源服务）
//
// AltSource JSON 容错解析。字段以 base 模型为准
// （LiveStore-rename 只读核实）：
// - Source: name / subtitle / description / iconURL / headerURL /
//   website / tintColor / apps / news / featuredApps / identifier
// - StoreApp: name / bundleIdentifier / developerName / subtitle /
//   localizedDescription / iconURL / screenshots|screenshotURLs /
//   tintColor / category / versions[] / releaseChannels[] /
//   旧格式 version+versionDate+versionDescription+downloadURL+size
// - AppVersion: version / buildVersion / date /
//   localizedDescription / downloadURL / size / sha256 /
//   minOSVersion / maxOSVersion
// - ReleaseTrack: track / releases[]
// - NewsItem: title / identifier / caption / date / imageURL /
//   appID / url
//
// 容错原则：单个坏应用/坏版本/坏新闻条目跳过，不拖垮整源；
// 源本体缺 name 或 apps 不是数组等结构性错误明确抛
// AppError.validation，绝不崩、绝不伪造空源冒充成功。

import Foundation

/// AltSource 解析器（纯函数，可单测）。
public enum AltSourceParser {

    /// 解析一份 AltSource JSON 为源记录。
    ///
    /// - Parameters:
    ///   - data: 抓取到的原始 JSON。
    ///   - sourceURL: 抓取地址（源标识由它规范化，与 base
    ///     一致：feed 内 identifier 字段不作主键）。
    /// - Throws: 结构性错误抛 `AppError.validation`。
    public static func parse(data: Data, sourceURL: URL) throws -> SourceRecord {
        guard let identifier = SourceIdentifier.normalized(sourceURL) else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.invalidURL", sourceURL.absoluteString))
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw AppError.validation(
                reason: LocalizedText.string("sources.error.invalidJSON", error.localizedDescription)
            )
        }
        guard let root = object as? [String: Any] else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.notAltSourceObject"))
        }
        guard let name = nonEmptyString(root["name"]) else {
            throw AppError.validation(reason: LocalizedText.string("sources.error.missingName"))
        }
        // apps 缺失按空源处理（base decodeIfPresent ?? []）；
        // 存在但不是数组是结构性错误，明确报错。
        var apps: [SourceApp] = []
        if let rawApps = root["apps"] {
            guard let appList = rawApps as? [Any] else {
                throw AppError.validation(reason: LocalizedText.string("sources.error.appsNotArray"))
            }
            var seenBundleIDs = Set<String>()
            for rawApp in appList {
                guard let app = parseApp(rawApp),
                      !seenBundleIDs.contains(app.bundleIdentifier)
                else { continue }
                seenBundleIDs.insert(app.bundleIdentifier)
                apps.append(app)
            }
        }
        var news: [SourceNewsItem] = []
        if let newsList = root["news"] as? [Any] {
            news = newsList.compactMap(parseNewsItem)
        }
        let featured = (root["featuredApps"] as? [Any])?
            .compactMap { $0 as? String } ?? []
        return SourceRecord(
            id: identifier,
            sourceURL: sourceURL,
            name: name,
            subtitle: nonEmptyString(root["subtitle"]),
            localizedDescription: nonEmptyString(root["description"]),
            iconURL: urlValue(root["iconURL"]),
            headerImageURL: urlValue(root["headerURL"]),
            websiteURL: urlValue(root["website"]),
            tintColorHex: nonEmptyString(root["tintColor"]),
            apps: apps,
            news: news,
            featuredAppBundleIdentifiers: featured
        )
    }

    // MARK: - 应用

    private static func parseApp(_ raw: Any) -> SourceApp? {
        guard let dict = raw as? [String: Any],
              let name = nonEmptyString(dict["name"]),
              let bundleIdentifier = nonEmptyString(dict["bundleIdentifier"])
        else { return nil }

        var versions: [SourceAppVersion] = []
        // releaseChannels[]（新格式）：每通道 releases[] 打通道标。
        if let channels = dict["releaseChannels"] as? [Any] {
            for rawChannel in channels {
                guard let channel = rawChannel as? [String: Any],
                      let track = nonEmptyString(channel["track"]),
                      let releases = channel["releases"] as? [Any]
                else { continue }
                versions.append(contentsOf: releases.compactMap {
                    parseVersion($0, channel: track)
                })
            }
        }
        // versions[]（标准格式）。
        if versions.isEmpty, let rawVersions = dict["versions"] as? [Any] {
            versions = rawVersions.compactMap { parseVersion($0, channel: nil) }
        }
        // 旧格式：顶层 version + downloadURL。
        if versions.isEmpty,
           let version = nonEmptyString(dict["version"]),
           let downloadURL = urlValue(dict["downloadURL"]) {
            versions = [SourceAppVersion(
                version: version,
                date: dateValue(dict["versionDate"]),
                localizedDescription: nonEmptyString(dict["versionDescription"]),
                downloadURL: downloadURL,
                size: int64Value(dict["size"])
            )]
        }
        // 无可用版本的应用仍保留展示（详情页无安装入口），
        // 不整行丢弃——源里有它，用户应能看到。
        return SourceApp(
            name: name,
            bundleIdentifier: bundleIdentifier,
            developerName: nonEmptyString(dict["developerName"]),
            subtitle: nonEmptyString(dict["subtitle"]),
            localizedDescription: nonEmptyString(dict["localizedDescription"]),
            iconURL: urlValue(dict["iconURL"]),
            screenshotURLs: screenshotURLs(dict),
            tintColorHex: nonEmptyString(dict["tintColor"]),
            category: nonEmptyString(dict["category"]),
            versions: versions
        )
    }

    private static func parseVersion(_ raw: Any, channel: String?) -> SourceAppVersion? {
        guard let dict = raw as? [String: Any],
              let version = nonEmptyString(dict["version"]),
              let downloadURL = urlValue(dict["downloadURL"])
        else { return nil }
        return SourceAppVersion(
            version: version,
            buildVersion: nonEmptyString(dict["buildVersion"]),
            date: dateValue(dict["date"]),
            localizedDescription: nonEmptyString(dict["localizedDescription"]),
            downloadURL: downloadURL,
            size: int64Value(dict["size"]),
            sha256: nonEmptyString(dict["sha256"]),
            minOSVersion: nonEmptyString(dict["minOSVersion"]),
            maxOSVersion: nonEmptyString(dict["maxOSVersion"]),
            channel: channel ?? nonEmptyString(dict["channel"])
        )
    }

    private static func screenshotURLs(_ dict: [String: Any]) -> [URL] {
        // screenshots: [String] 或 [{imageURL: String}] 两种形态。
        if let screenshots = dict["screenshots"] as? [Any] {
            let urls = screenshots.compactMap { item -> URL? in
                if let string = item as? String {
                    return urlValue(string)
                }
                if let object = item as? [String: Any] {
                    return urlValue(object["imageURL"])
                }
                return nil
            }
            if !urls.isEmpty { return urls }
        }
        if let legacy = dict["screenshotURLs"] as? [Any] {
            return legacy.compactMap { urlValue($0) }
        }
        return []
    }

    // MARK: - 新闻

    private static func parseNewsItem(_ raw: Any) -> SourceNewsItem? {
        guard let dict = raw as? [String: Any],
              let title = nonEmptyString(dict["title"]),
              let identifier = nonEmptyString(dict["identifier"])
        else { return nil }
        return SourceNewsItem(
            title: title,
            identifier: identifier,
            caption: nonEmptyString(dict["caption"]),
            date: dateValue(dict["date"]),
            imageURL: urlValue(dict["imageURL"]),
            appBundleIdentifier: nonEmptyString(dict["appID"]),
            url: urlValue(dict["url"])
        )
    }

    // MARK: - 标量容错

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let string = raw as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func urlValue(_ raw: Any?) -> URL? {
        guard let string = nonEmptyString(raw),
              let url = URL(string: string),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let number = raw as? NSNumber { return number.int64Value }
        if let string = raw as? String { return Int64(string) }
        return nil
    }

    private static func dateValue(_ raw: Any?) -> Date? {
        guard let string = nonEmptyString(raw) else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: string) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: string) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }
}
