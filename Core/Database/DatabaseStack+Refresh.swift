// DatabaseStack+Refresh.swift — LiveStore Phase 5
//
// 刷新管线的数据层：已安装应用查询、刷新结果落盘、刷新历史读写。
// 实体与属性名以模型 v2 为准（InstalledApp / InstalledExtension /
// RefreshAttempt），全部走后台上下文，与 `recordInstallation` 同款。
//
// 语义（与 base 一致）：
// - 每次刷新尝试（成功 / 失败 / 取消）都写一条 RefreshAttempt，带
//   method 与错误文本；客人应用无 DB 行时也写（installedApp 为空）。
// - 只有成功才推进 InstalledApp.refreshedDate / expirationDate；
//   失败不许把过期日往后挪，冒充续签成功。

import CoreData
import Foundation

/// 已安装应用的只读记录（刷新管线用）。
public struct InstalledAppRecord: Sendable, Equatable, Identifiable {
    /// Bundle ID（重签后的标识，刷新描述文件按它取）。
    public var bundleIdentifier: String
    /// 展示名。
    public var name: String
    /// 安装目标原始值（guest / sideloaded，见 `InstallationTarget`）。
    public var target: String
    /// 是否活动应用。
    public var isActive: Bool
    /// 描述文件过期日（未知为 nil）。
    public var expirationDate: Date?
    /// 上次成功刷新时间。
    public var refreshedDate: Date
    /// 扩展的 Bundle ID 列表（刷新时逐个取描述文件注入）。
    public var extensionBundleIdentifiers: [String]
    /// 是否隐藏（模型 v3；首页默认不显示，三击计数后显示）。
    public var isHidden: Bool
    /// 应用图标数据（模型 v3；安装时从 IPA 元数据落盘，未知为 nil）。
    public var iconData: Data?

    public var id: String { bundleIdentifier }

    public init(
        bundleIdentifier: String,
        name: String,
        target: String,
        isActive: Bool,
        expirationDate: Date?,
        refreshedDate: Date,
        extensionBundleIdentifiers: [String] = [],
        isHidden: Bool = false,
        iconData: Data? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.target = target
        self.isActive = isActive
        self.expirationDate = expirationDate
        self.refreshedDate = refreshedDate
        self.extensionBundleIdentifiers = extensionBundleIdentifiers
        self.isHidden = isHidden
        self.iconData = iconData
    }
}

/// 一条刷新历史（RefreshAttempt 的只读投影）。
public struct RefreshHistoryEntry: Sendable, Equatable, Identifiable {
    /// 记录标识。
    public var id: String
    /// 被刷新应用的 Bundle ID。
    public var bundleIdentifier: String
    /// 尝试完成时间。
    public var date: Date
    /// 是否成功。
    public var succeeded: Bool
    /// 失败原因（成功为 nil）。
    public var errorMessage: String?
    /// 刷新方式原始值（`RefreshMethod.rawValue`）。
    public var method: String?

    public init(
        id: String,
        bundleIdentifier: String,
        date: Date,
        succeeded: Bool,
        errorMessage: String?,
        method: String?
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.date = date
        self.succeeded = succeeded
        self.errorMessage = errorMessage
        self.method = method
    }
}

extension DatabaseStack {

    /// 按 Bundle ID 查一条已安装应用记录（含扩展 ID）；无记录返回 nil。
    public func installedAppRecord(bundleID: String) async throws -> InstalledAppRecord? {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(format: "%K == %@", "bundleIdentifier", bundleID)
            request.fetchLimit = 1
            guard let object = try context.fetch(request).first else { return nil }
            return Self.makeRecord(object)
        }
    }

    /// 全部活动侧载应用，按过期日升序（最先过期的先刷；未知过期日排最后）。
    public func activeSideloadedApps() async throws -> [InstalledAppRecord] {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(
                format: "%K == %@ AND %K == %@",
                "target", "sideloaded",
                "isActive", NSNumber(value: true)
            )
            let records = try context.fetch(request).map(Self.makeRecord)
            return records.sorted { lhs, rhs in
                switch (lhs.expirationDate, rhs.expirationDate) {
                case let (left?, right?): return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.bundleIdentifier < rhs.bundleIdentifier
                }
            }
        }
    }

    /// 全部已安装应用记录（侧载 + 容器，含非活动），按名称排序。
    /// 设置 · 描述文件 / 数据管理只读列表用（Wave 4a）。
    public func allInstalledApps() async throws -> [InstalledAppRecord] {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            let records = try context.fetch(request).map(Self.makeRecord)
            return records.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }

    /// 落盘一次刷新尝试：写历史行；成功时同步推进应用的刷新/过期日。
    ///
    /// - Parameters:
    ///   - bundleID: 被刷新应用的 Bundle ID。
    ///   - succeeded: 是否成功。
    ///   - method: 刷新方式。
    ///   - errorMessage: 失败原因（成功传 nil）。
    ///   - expirationDate: 成功时新描述文件的过期日（客人刷新传 nil）。
    ///   - date: 尝试完成时间。
    public func recordRefreshResult(
        bundleID: String,
        succeeded: Bool,
        method: RefreshMethod,
        errorMessage: String?,
        expirationDate: Date?,
        date: Date
    ) async throws {
        let context = newBackgroundContext()
        try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(format: "%K == %@", "bundleIdentifier", bundleID)
            request.fetchLimit = 1
            let app = try context.fetch(request).first

            if succeeded, let app {
                app.setValue(date, forKey: "refreshedDate")
                if let expirationDate {
                    app.setValue(expirationDate, forKey: "expirationDate")
                }
                // 扩展行同步推进（过期日以主描述文件为准，与 base 一致：
                // 扩展 profile 与主 profile 同批签发、同期过期）。
                if let extensions = app.value(forKey: "appExtensions") as? Set<NSManagedObject> {
                    for ext in extensions {
                        ext.setValue(date, forKey: "refreshedDate")
                        if let expirationDate {
                            ext.setValue(expirationDate, forKey: "expirationDate")
                        }
                    }
                }
            }

            let attempt = NSEntityDescription.insertNewObject(
                forEntityName: "RefreshAttempt", into: context
            )
            attempt.setValue(UUID().uuidString, forKey: "identifier")
            attempt.setValue(bundleID, forKey: "bundleIdentifier")
            attempt.setValue(date, forKey: "date")
            attempt.setValue(succeeded, forKey: "succeeded")
            attempt.setValue(errorMessage, forKey: "errorMessage")
            attempt.setValue(method.rawValue, forKey: "method")
            if let app {
                attempt.setValue(app, forKey: "installedApp")
            }
            try context.save()
        }
    }

    /// 落盘一条「自动续签已跳过」记录（srv 2026-12-10）：满
    /// 间隔检查时全部应用剩余均大于设定剩余天数，未执行
    /// 续签。只写 RefreshAttempt 行（method =
    /// `autoRenewSkipped`，详情存 errorMessage 字段供历史行
    /// 展示），绝不推进任何应用的 refreshedDate /
    /// expirationDate——跳过不是一次刷新尝试。succeeded 存
    /// false 仅为避开成功推进语义，历史呈现按 method 识别
    /// 为中性跳过，不显示失败。
    public func recordAutoRenewSkip(
        bundleID: String,
        detail: String,
        date: Date
    ) async throws {
        let context = newBackgroundContext()
        try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(format: "%K == %@", "bundleIdentifier", bundleID)
            request.fetchLimit = 1
            let app = try context.fetch(request).first

            let attempt = NSEntityDescription.insertNewObject(
                forEntityName: "RefreshAttempt", into: context
            )
            attempt.setValue(UUID().uuidString, forKey: "identifier")
            attempt.setValue(bundleID, forKey: "bundleIdentifier")
            attempt.setValue(date, forKey: "date")
            attempt.setValue(false, forKey: "succeeded")
            attempt.setValue(detail, forKey: "errorMessage")
            attempt.setValue(RefreshMethod.autoRenewSkipped.rawValue, forKey: "method")
            if let app {
                attempt.setValue(app, forKey: "installedApp")
            }
            try context.save()
        }
    }

    /// 刷新历史（新到旧），最多 `limit` 条。
    public func refreshHistory(limit: Int = 100) async throws -> [RefreshHistoryEntry] {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "RefreshAttempt")
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            request.fetchLimit = max(1, limit)
            return try context.fetch(request).map(Self.makeHistoryEntry)
        }
    }

    /// 最近一次刷新尝试（My Apps 历史头用）；无记录返回 nil。
    public func latestRefreshAttempt() async throws -> RefreshHistoryEntry? {
        try await refreshHistory(limit: 1).first
    }

    /// 删除单条刷新历史记录（只删 RefreshAttempt 行本身，
    /// 不动 InstalledApp / 扩展行与应用本体）。按记录
    /// identifier 定位；无此记录返回 false（不新建、不误删
    /// 同 bundleID 的其他尝试）。
    @discardableResult
    public func deleteRefreshHistoryEntry(id: String) async throws -> Bool {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "RefreshAttempt")
            request.predicate = NSPredicate(format: "%K == %@", "identifier", id)
            request.fetchLimit = 1
            guard let object = try context.fetch(request).first else { return false }
            context.delete(object)
            try context.save()
            return true
        }
    }

    /// 清除全部刷新历史记录（只删 RefreshAttempt 行，
    /// 不动应用记录与应用本体）；返回实际删除条数。
    /// 逐行删除而非 NSBatchDeleteRequest：历史量级有限，
    /// 且逐行删除与其它上下文的合并语义与单条删除一致。
    @discardableResult
    public func clearRefreshHistory() async throws -> Int {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "RefreshAttempt")
            let objects = try context.fetch(request)
            guard !objects.isEmpty else { return 0 }
            for object in objects {
                context.delete(object)
            }
            try context.save()
            return objects.count
        }
    }

    // MARK: - 投影

    private static func makeRecord(_ object: NSManagedObject) -> InstalledAppRecord {
        let extensions = (object.value(forKey: "appExtensions") as? Set<NSManagedObject>) ?? []
        let extensionIDs = extensions
            .compactMap { $0.value(forKey: "bundleIdentifier") as? String }
            .sorted()
        return InstalledAppRecord(
            bundleIdentifier: object.value(forKey: "bundleIdentifier") as? String ?? "",
            name: object.value(forKey: "name") as? String ?? "",
            target: object.value(forKey: "target") as? String ?? "",
            isActive: object.value(forKey: "isActive") as? Bool ?? false,
            expirationDate: object.value(forKey: "expirationDate") as? Date,
            refreshedDate: object.value(forKey: "refreshedDate") as? Date ?? Date(timeIntervalSince1970: 0),
            extensionBundleIdentifiers: extensionIDs,
            isHidden: object.value(forKey: "isHidden") as? Bool ?? false,
            iconData: object.value(forKey: "iconData") as? Data
        )
    }

    private static func makeHistoryEntry(_ object: NSManagedObject) -> RefreshHistoryEntry {
        RefreshHistoryEntry(
            id: object.value(forKey: "identifier") as? String ?? UUID().uuidString,
            bundleIdentifier: object.value(forKey: "bundleIdentifier") as? String ?? "",
            date: object.value(forKey: "date") as? Date ?? Date(timeIntervalSince1970: 0),
            succeeded: object.value(forKey: "succeeded") as? Bool ?? false,
            errorMessage: object.value(forKey: "errorMessage") as? String,
            method: object.value(forKey: "method") as? String
        )
    }
}
