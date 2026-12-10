// RecordInstallationTests.swift — LiveStore 批次 3 P10（P2-5）
//
// DatabaseStack.recordInstallation 直接测试：此前只有刷新 /
// 安装管线测试间接种子调用，无一断言其 upsert 语义。本文件
// 用真实内存库（DatabaseStack(inMemory: true)，与既有测试
// 同款）直测：新建落盘、upsert 幂等、字段刷新、expiry /
// 名称 / 版本 / 图标空值不覆盖、非法 Bundle ID 拒绝且不
// 落盘、新建行回退值。无替身冒充。

import CoreData
import Foundation
import XCTest

@testable import LiveStore

final class RecordInstallationTests: XCTestCase {

    private let installedAt = Date(timeIntervalSince1970: 1_700_000_000)
    private let refreshedAt = Date(timeIntervalSince1970: 1_700_086_400)
    private let expiry = Date(timeIntervalSince1970: 1_700_604_800)
    private let laterExpiry = Date(timeIntervalSince1970: 1_701_209_600)

    // MARK: - 新建

    func testRecordInstallationCreatesRow() async throws {
        let database = try DatabaseStack(inMemory: true)
        let icon = Data([0x89, 0x50, 0x4E, 0x47])
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: installedAt,
            profileExpirationDate: expiry,
            appName: "Alpha",
            appVersion: "1.2.3",
            iconData: icon
        ))

        let all = try await database.allInstalledApps()
        XCTAssertEqual(all.count, 1)
        let record = try XCTUnwrap(all.first)
        XCTAssertEqual(record.bundleIdentifier, "com.example.alpha")
        XCTAssertEqual(record.name, "Alpha")
        XCTAssertEqual(record.target, InstallationTarget.sideloaded.rawValue)
        XCTAssertTrue(record.isActive)
        XCTAssertFalse(record.isHidden)
        XCTAssertEqual(record.expirationDate, expiry)
        XCTAssertEqual(record.refreshedDate, installedAt)
        XCTAssertEqual(record.iconData, icon)

        let raw = try await rawRow(database, bundleID: "com.example.alpha")
        XCTAssertEqual(raw.version, "1.2.3")
        XCTAssertEqual(raw.installedDate, installedAt)
    }

    func testNewRowFallbacksWhenOptionalFieldsMissing() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.bare",
            target: .guest,
            installedAt: installedAt
        ))

        let record = try await database.installedAppRecord(
            bundleID: "com.example.bare"
        )
        let unwrapped = try XCTUnwrap(record)
        // 名称回退 Bundle ID，过期日 / 图标诚实为空，不伪造。
        XCTAssertEqual(unwrapped.name, "com.example.bare")
        XCTAssertNil(unwrapped.expirationDate)
        XCTAssertNil(unwrapped.iconData)
        let raw = try await rawRow(database, bundleID: "com.example.bare")
        XCTAssertEqual(raw.version, "")
    }

    // MARK: - Upsert 幂等 + 字段刷新

    func testUpsertIsIdempotentAndRefreshesFields() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.alpha",
            target: .guest,
            installedAt: installedAt,
            profileExpirationDate: expiry,
            appName: "Alpha",
            appVersion: "1.0",
            iconData: Data([0x01])
        ))
        // 用户隐藏该应用：重装不得取消隐藏。
        try await setHidden(database, bundleID: "com.example.alpha", hidden: true)

        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-2",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: refreshedAt,
            profileExpirationDate: laterExpiry,
            appName: "Alpha Renamed",
            appVersion: "2.0",
            iconData: Data([0x02])
        ))

        let all = try await database.allInstalledApps()
        XCTAssertEqual(all.count, 1, "upsert 不得产生重复行")
        let record = try XCTUnwrap(all.first)
        XCTAssertEqual(record.name, "Alpha Renamed")
        XCTAssertEqual(record.target, InstallationTarget.sideloaded.rawValue)
        XCTAssertEqual(record.expirationDate, laterExpiry)
        XCTAssertEqual(record.refreshedDate, refreshedAt)
        XCTAssertEqual(record.iconData, Data([0x02]))
        XCTAssertTrue(record.isHidden, "重装不改动 isHidden")

        let raw = try await rawRow(database, bundleID: "com.example.alpha")
        XCTAssertEqual(raw.version, "2.0")
        XCTAssertEqual(raw.installedDate, installedAt, "installedDate 保留首次安装时间")
    }

    func testDistinctBundleIDsCreateDistinctRows() async throws {
        let database = try DatabaseStack(inMemory: true)
        for bundleID in ["com.example.alpha", "com.example.beta"] {
            try await database.recordInstallation(InstallationRecord(
                taskIdentifier: UUID().uuidString,
                bundleIdentifier: bundleID,
                target: .sideloaded,
                installedAt: installedAt
            ))
        }
        let all = try await database.allInstalledApps()
        XCTAssertEqual(
            Set(all.map(\.bundleIdentifier)),
            ["com.example.alpha", "com.example.beta"]
        )
    }

    // MARK: - 空值不覆盖

    func testNilExpiryAndMissingFieldsDoNotOverwriteExisting() async throws {
        let database = try DatabaseStack(inMemory: true)
        let icon = Data([0x89, 0x50])
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: installedAt,
            profileExpirationDate: expiry,
            appName: "Alpha",
            appVersion: "1.0",
            iconData: icon
        ))

        // 第二次记录不携带过期日 / 名称 / 版本 / 图标（如客人
        // 安装无证书）：已有值必须保留，只推进 refreshedDate
        // 与 target。
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-2",
            bundleIdentifier: "com.example.alpha",
            target: .guest,
            installedAt: refreshedAt
        ))

        let record = try await database.installedAppRecord(
            bundleID: "com.example.alpha"
        )
        let unwrapped = try XCTUnwrap(record)
        XCTAssertEqual(unwrapped.expirationDate, expiry, "expiry nil 不得覆盖已有过期日")
        XCTAssertEqual(unwrapped.name, "Alpha")
        XCTAssertEqual(unwrapped.iconData, icon)
        XCTAssertEqual(unwrapped.refreshedDate, refreshedAt)
        XCTAssertEqual(unwrapped.target, InstallationTarget.guest.rawValue)
        let raw = try await rawRow(database, bundleID: "com.example.alpha")
        XCTAssertEqual(raw.version, "1.0")
    }

    func testEmptyNameAndVersionDoNotOverwriteExisting() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: installedAt,
            appName: "Alpha",
            appVersion: "1.0"
        ))
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-2",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: refreshedAt,
            appName: "",
            appVersion: ""
        ))

        let record = try await database.installedAppRecord(
            bundleID: "com.example.alpha"
        )
        XCTAssertEqual(record?.name, "Alpha")
        let raw = try await rawRow(database, bundleID: "com.example.alpha")
        XCTAssertEqual(raw.version, "1.0")
    }

    // MARK: - 非法 Bundle ID 拒绝

    func testInvalidBundleIDsAreRejectedAndNotPersisted() async throws {
        let database = try DatabaseStack(inMemory: true)
        let invalid = [
            "",
            "com/example",
            "com..example",
            ".com.example",
            "com.example.",
            "com example",
            "../com.example",
        ]
        for bundleID in invalid {
            do {
                try await database.recordInstallation(InstallationRecord(
                    taskIdentifier: "task-invalid",
                    bundleIdentifier: bundleID,
                    target: .sideloaded,
                    installedAt: installedAt
                ))
                XCTFail("非法 Bundle ID 应被拒绝：\(bundleID.debugDescription)")
            } catch {
                // 预期：BundleIDValidator 抛错，拒绝落盘。
            }
        }
        let all = try await database.allInstalledApps()
        XCTAssertTrue(all.isEmpty, "被拒绝的记录不得落盘")
    }

    func testInvalidBundleIDDoesNotMutateExistingRow() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: installedAt,
            profileExpirationDate: expiry,
            appName: "Alpha",
            appVersion: "1.0"
        ))
        do {
            try await database.recordInstallation(InstallationRecord(
                taskIdentifier: "task-2",
                bundleIdentifier: "com.example.alpha/",
                target: .guest,
                installedAt: refreshedAt,
                appName: "Hijacked"
            ))
            XCTFail("非法 Bundle ID 应被拒绝")
        } catch {
            // 预期拒绝。
        }
        let all = try await database.allInstalledApps()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.name, "Alpha")
        XCTAssertEqual(all.first?.refreshedDate, installedAt)
    }

    // MARK: - 原始行读取（投影未暴露 version / installedDate）

// MARK: 扩展行同步（刷新续签扩展 profile 的数据来源）

    func testRecordInstallationSyncsExtensionRows() async throws {
        let database = try DatabaseStack(inMemory: true)
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: installedAt,
            profileExpirationDate: expiry,
            appName: "Alpha",
            extensionBundleIdentifiers: [
                "com.example.alpha.widget",
                "com.example.alpha.share",
                // 重复 / 与父相同 / 非法：跳过不拖垮记录。
                "com.example.alpha.widget",
                "com.example.alpha",
                "not a bundle id",
            ]
        ))
        var record = try await database.installedAppRecord(
            bundleID: "com.example.alpha"
        )
        XCTAssertEqual(
            record?.extensionBundleIdentifiers,
            ["com.example.alpha.share", "com.example.alpha.widget"]
        )

        // 重装时扩展增删随本次列表同步（share 移除）。
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-2",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: refreshedAt,
            profileExpirationDate: laterExpiry,
            extensionBundleIdentifiers: ["com.example.alpha.widget"]
        ))
        record = try await database.installedAppRecord(
            bundleID: "com.example.alpha"
        )
        XCTAssertEqual(
            record?.extensionBundleIdentifiers,
            ["com.example.alpha.widget"]
        )

        // nil（无元数据路径，如宿主自条目）不动已有扩展行。
        try await database.recordInstallation(InstallationRecord(
            taskIdentifier: "task-3",
            bundleIdentifier: "com.example.alpha",
            target: .sideloaded,
            installedAt: refreshedAt
        ))
        record = try await database.installedAppRecord(
            bundleID: "com.example.alpha"
        )
        XCTAssertEqual(
            record?.extensionBundleIdentifiers,
            ["com.example.alpha.widget"]
        )
    }

    private struct RawRow {
        var version: String?
        var installedDate: Date?
    }

    private func rawRow(
        _ database: DatabaseStack,
        bundleID: String
    ) async throws -> RawRow {
        let context = database.newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(
                format: "%K == %@", "bundleIdentifier", bundleID
            )
            request.fetchLimit = 1
            let object = try XCTUnwrap(try context.fetch(request).first)
            return RawRow(
                version: object.value(forKey: "version") as? String,
                installedDate: object.value(forKey: "installedDate") as? Date
            )
        }
    }

    private func setHidden(
        _ database: DatabaseStack,
        bundleID: String,
        hidden: Bool
    ) async throws {
        let context = database.newBackgroundContext()
        try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(
                format: "%K == %@", "bundleIdentifier", bundleID
            )
            request.fetchLimit = 1
            let object = try XCTUnwrap(try context.fetch(request).first)
            object.setValue(hidden, forKey: "isHidden")
            try context.save()
        }
    }
}
