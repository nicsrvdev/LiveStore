// WidgetDataTests.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 小组件数据通道测试：widget_data.json 编解码、发布组装
// （活动口径 / 排序 / 隐藏排除 / 图标表）、共享容器读写与
// 陈旧图标清理、空态判定、分页与深链。
// 依赖主 App target 包含 `Widget/WidgetDataModels.swift`
// （协调者 pbxproj 例外集串行事项）。

import Foundation
import XCTest

@testable import LiveStore

/// 记录时间线重载次数（线程安全）。
private final class ReloadRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }
    func increment() { lock.withLock { _count += 1 } }
}

final class WidgetDataTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func record(
        _ bundleID: String,
        name: String,
        target: String = "sideloaded",
        isActive: Bool = true,
        expiration: Date?,
        isHidden: Bool = false,
        iconData: Data? = nil
    ) -> InstalledAppRecord {
        InstalledAppRecord(
            bundleIdentifier: bundleID,
            name: name,
            target: target,
            isActive: isActive,
            expirationDate: expiration,
            refreshedDate: now.addingTimeInterval(-2 * 24 * 60 * 60),
            isHidden: isHidden,
            iconData: iconData
        )
    }

    // MARK: - 编解码

    func testSnapshotCodableRoundTrip() throws {
        let snapshot = WidgetDataSnapshot(
            activeApps: [
                WidgetAppItem(
                    name: "Alpha", bundleIdentifier: "com.example.alpha",
                    expirationDate: now.addingTimeInterval(5 * 24 * 60 * 60),
                    refreshedDate: now, tintColorHex: nil
                ),
            ],
            allApps: [
                WidgetAppItem(
                    name: "Beta", bundleIdentifier: "com.example.beta",
                    expirationDate: nil, refreshedDate: now, tintColorHex: "#FF8800"
                ),
            ],
            lastUpdated: now
        )
        let decoded = try WidgetDataStore.decode(WidgetDataStore.encode(snapshot))
        XCTAssertEqual(decoded, snapshot)
        XCTAssertFalse(decoded.isEmpty)
    }

    func testEmptySnapshot判定() {
        XCTAssertTrue(WidgetDataSnapshot(lastUpdated: now).isEmpty)
        let onlyAll = WidgetDataSnapshot(
            allApps: [WidgetAppItem(
                name: "A", bundleIdentifier: "com.example.a",
                expirationDate: nil, refreshedDate: now
            )],
            lastUpdated: now
        )
        XCTAssertFalse(onlyAll.isEmpty)
    }

    func testDaysRemaining() {
        let item = WidgetAppItem(
            name: "A", bundleIdentifier: "com.example.a",
            expirationDate: Calendar.current.date(
                byAdding: .day, value: 3, to: Calendar.current.startOfDay(for: now)
            ),
            refreshedDate: now
        )
        XCTAssertEqual(item.daysRemaining(asOf: now), 3)
        let unknown = WidgetAppItem(
            name: "B", bundleIdentifier: "com.example.b",
            expirationDate: nil, refreshedDate: now
        )
        XCTAssertNil(unknown.daysRemaining(asOf: now))
    }

    /// 剩余天数向上取整口径（列表 / 自条目 / Widget / 横幅共用
    /// `Date.remainingDays(asOf:)`）：真机回归——刷新成功后
    /// profile 剩余约 6.x 天，旧整天截断显示 6，应回 7。
    func testRemainingDaysRoundingBoundaries() {
        let day: TimeInterval = 24 * 3600
        func days(_ offset: TimeInterval) -> Int {
            now.addingTimeInterval(offset).remainingDays(asOf: now)
        }
        // 刚刷新：6.9 天 → 7；正好 7 天 → 7；7 天多 1 分钟 → 8。
        XCTAssertEqual(days(6.9 * day), 7)
        XCTAssertEqual(days(7 * day), 7)
        XCTAssertEqual(days(7 * day + 60), 8)
        // 整天边界不虚增：正好 6 天 → 6，6 天多 1 分钟 → 7。
        XCTAssertEqual(days(6 * day), 6)
        XCTAssertEqual(days(6 * day + 60), 7)
        // 不足一天 → 1（不显示 0 误报到期）。
        XCTAssertEqual(days(0.1 * day), 1)
        XCTAssertEqual(days(60), 1)
        // 正好到期 → 0；已过期为负数（绝对值向上取整，
        // Widget 据此显示已过期，列表侧 max(0, …) 显示 0）。
        XCTAssertEqual(days(0), 0)
        XCTAssertEqual(days(-60), -1)
        XCTAssertEqual(days(-0.1 * day), -1)
        XCTAssertEqual(days(-1 * day), -1)
        XCTAssertEqual(days(-1.1 * day), -2)
        // Widget 条目同口径：刚刷新 6.9 天 → 7，过期 → 负数。
        let refreshed = WidgetAppItem(
            name: "A", bundleIdentifier: "com.example.a",
            expirationDate: now.addingTimeInterval(6.9 * day),
            refreshedDate: now
        )
        XCTAssertEqual(refreshed.daysRemaining(asOf: now), 7)
        let expired = WidgetAppItem(
            name: "A", bundleIdentifier: "com.example.a",
            expirationDate: now.addingTimeInterval(-3600),
            refreshedDate: now
        )
        XCTAssertEqual(expired.daysRemaining(asOf: now), -1)
    }

    // MARK: - 发布组装

    func testAssembleActive口径与排序() {
        let soon = now.addingTimeInterval(1 * 24 * 60 * 60)
        let later = now.addingTimeInterval(6 * 24 * 60 * 60)
        let records = [
            record("com.example.later", name: "Later", expiration: later),
            record("com.example.soon", name: "Soon", expiration: soon),
            record("com.example.unknown", name: "Unknown", expiration: nil),
            // 非活动侧载：不进 active，进 all。
            record("com.example.inactive", name: "Inactive",
                   isActive: false, expiration: soon),
            // 容器应用：不进 active（无续签到期概念），进 all。
            record("com.example.guest", name: "Guest",
                   target: "guest", expiration: nil),
            // 隐藏应用：两组都不进。
            record("com.example.hidden", name: "Hidden",
                   expiration: soon, isHidden: true),
            // 空 bundle ID 与重复 bundle ID：丢弃。
            record("", name: "Empty", expiration: soon),
            record("com.example.soon", name: "SoonCopy", expiration: later),
        ]
        let assembled = WidgetDataPublisher.assemble(records: records, now: now)
        XCTAssertEqual(
            assembled.snapshot.activeApps.map(\.bundleIdentifier),
            ["com.example.soon", "com.example.later", "com.example.unknown"]
        )
        XCTAssertEqual(
            Set(assembled.snapshot.allApps.map(\.bundleIdentifier)),
            [
                "com.example.later", "com.example.soon", "com.example.unknown",
                "com.example.inactive", "com.example.guest",
            ]
        )
        XCTAssertEqual(assembled.snapshot.lastUpdated, now)
    }

    func testAssembleIcons只收有图标的可见应用() {
        let icon = Data([0x89, 0x50, 0x4E, 0x47])
        let records = [
            record("com.example.with", name: "With",
                   expiration: nil, iconData: icon),
            record("com.example.without", name: "Without", expiration: nil),
            record("com.example.empty", name: "Empty",
                   expiration: nil, iconData: Data()),
            record("com.example.hidden", name: "Hidden",
                   expiration: nil, isHidden: true, iconData: icon),
        ]
        let assembled = WidgetDataPublisher.assemble(records: records, now: now)
        XCTAssertEqual(assembled.icons, ["com.example.with": icon])
    }

    // MARK: - 容器读写

    func testPublish写入快照图标并重载() async throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: container, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: container) }

        // 预置陈旧图标：发布后应被清掉。
        let iconDir = WidgetDataStore.iconDirectoryURL(in: container)
        try FileManager.default.createDirectory(
            at: iconDir, withIntermediateDirectories: true
        )
        let stale = iconDir.appendingPathComponent("com.example.gone.png")
        try Data([1]).write(to: stale)

        let icon = Data([0x89, 0x50])
        let records = [record(
            "com.example.alpha", name: "Alpha",
            expiration: now.addingTimeInterval(5 * 24 * 60 * 60),
            iconData: icon
        )]
        let reloads = ReloadRecorder()
        let fixedNow = now
        let publisher = WidgetDataPublisher(
            recordsProvider: { records },
            containerURLProvider: { container },
            reloadTimelines: { reloads.increment() },
            now: { fixedNow }
        )
        let published = try await publisher.publish()
        XCTAssertEqual(reloads.count, 1)
        XCTAssertEqual(published.activeApps.count, 1)

        let readBack = WidgetDataStore.readSnapshot(in: container)
        XCTAssertEqual(readBack, published)
        let iconURL = WidgetDataStore.iconURL(
            in: container, bundleIdentifier: "com.example.alpha"
        )
        XCTAssertEqual(try Data(contentsOf: iconURL), icon)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testPublish容器不可用抛错不假装成功() async throws {
        let publisher = WidgetDataPublisher(
            recordsProvider: { [] },
            containerURLProvider: { nil },
            reloadTimelines: { XCTFail("容器不可用时不许重载时间线") },
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )
        do {
            _ = try await publisher.publish()
            XCTFail("容器不可用必须抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "storage")
        } catch {
            XCTFail("应抛 AppError.storage，实际 \(error)")
        }
    }

    func testReadSnapshot无文件或损坏返回nil() throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: container, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: container) }

        XCTAssertNil(WidgetDataStore.readSnapshot(in: container))
        try Data("not json".utf8).write(
            to: WidgetDataStore.snapshotURL(in: container)
        )
        XCTAssertNil(WidgetDataStore.readSnapshot(in: container))
    }

    // MARK: - 路径与深链

    func testIconFileName防路径穿越() {
        XCTAssertEqual(
            WidgetDataStore.iconFileName(bundleIdentifier: "com.example.app"),
            "com.example.app.png"
        )
        let hostile = WidgetDataStore.iconFileName(bundleIdentifier: "../evil")
        XCTAssertFalse(hostile.contains("/"))
        XCTAssertTrue(hostile.hasSuffix(".png"))
    }

    func testDeepLink() {
        XCTAssertEqual(
            WidgetDataStore.appDeepLinkURL(bundleIdentifier: "com.example.app")?
                .absoluteString,
            "livestore://apps/com.example.app"
        )
        XCTAssertEqual(
            WidgetDataStore.appsDeepLinkURL?.absoluteString, "livestore://apps"
        )
    }

    // MARK: - 分页

    func testPagination翻页钳制不回绕() {
        let pagination = WidgetPagination(itemsPerPage: 3)
        let items = Array(1...7)
        XCTAssertEqual(pagination.currentPage(inItems: items), [1, 2, 3])
        XCTAssertEqual(pagination.targetPage(for: .down, inItems: items), [4, 5, 6])
        XCTAssertEqual(pagination.targetPage(for: .down, inItems: items), [7])
        // 已到尾：停在当前页。
        XCTAssertEqual(pagination.targetPage(for: .down, inItems: items), [7])
        XCTAssertEqual(pagination.targetPage(for: .up, inItems: items), [4, 5, 6])
        // 条目变少：页码钳制到最后一页。
        XCTAssertEqual(pagination.currentPage(inItems: [1, 2]), [1, 2])
        XCTAssertEqual(pagination.currentPage(inItems: [Int]()), [])
    }
}
