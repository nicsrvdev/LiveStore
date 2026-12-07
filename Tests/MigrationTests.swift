import CoreData
import XCTest
@testable import LiveStore

/// Wave 5 迁移测试：模型 v2、旧库映射、白名单、`recordInstallation`、
/// 证书迁移。全部用内存新库 + 临时目录里的旧库播种，不碰真实数据。
final class MigrationTests: XCTestCase {

    // MARK: - 桩证书存储（只记调用，不碰 Keychain）

    private final class StubCertificateStore: CertificateStore {
        var saved: [(data: Data, password: String, identifier: String)] = []

        func saveCertificate(p12Data: Data, password: String, identifier: String) async throws {
            saved.append((p12Data, password, identifier))
        }

        func loadCertificate(identifier: String) async throws -> Data {
            throw AppError.storage(reason: "stub 未实现读取")
        }

        func loadCertificatePassword(identifier: String) async throws -> String {
            throw AppError.storage(reason: "stub 未实现读取")
        }

        func deleteCertificate(identifier: String) async throws {}

        func listCertificateIdentifiers() async throws -> [String] { [] }
    }

    // MARK: - 辅助

    private func ephemeralSuite() -> (UserDefaults, String) {
        let name = "com.livestore.app.tests.\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: name) else {
            XCTFail("无法创建测试 UserDefaults suite")
            return (UserDefaults.standard, name)
        }
        return (suite, name)
    }

    private func fetchRows(entityName: String, in stack: DatabaseStack) throws -> [NSManagedObject] {
        let context = stack.newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
            return try context.fetch(request)
        }
    }

    private func tempLegacyStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("SideStore.sqlite")
    }

    /// 用 vendored 旧模型在临时位置建一个旧库并写入给定的行。
    private func seedLegacyStore(at url: URL, seed: (NSManagedObjectContext) -> Void) throws {
        let model = try LegacyStoreReader.loadLegacyModel()
        let container = NSPersistentContainer(name: "LegacyAltStore", managedObjectModel: model)
        container.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        let context = container.newBackgroundContext()
        try context.performAndWait {
            seed(context)
            try context.save()
        }
    }

    private func insertLegacyApp(
        in context: NSManagedObjectContext,
        bundleIdentifier: String,
        resignedBundleIdentifier: String
    ) -> NSManagedObject {
        let app = NSEntityDescription.insertNewObject(forEntityName: "InstalledApp", into: context)
        app.setValue(bundleIdentifier, forKey: "bundleIdentifier")
        app.setValue(resignedBundleIdentifier, forKey: "resignedBundleIdentifier")
        app.setValue("Example", forKey: "name")
        app.setValue("1.0", forKey: "version")
        app.setValue("42", forKey: "buildVersion")
        app.setValue(Date(timeIntervalSince1970: 1_700_000_000), forKey: "installedDate")
        app.setValue(Date(timeIntervalSince1970: 1_700_100_000), forKey: "refreshedDate")
        app.setValue(Date(timeIntervalSince1970: 1_700_700_000), forKey: "expirationDate")
        app.setValue(true, forKey: "isActive")
        return app
    }

    // MARK: - 模型 v2

    func testV2ModelLoads() throws {
        let stack = try DatabaseStack(inMemory: true)
        let model = stack.container.managedObjectModel
        let names = Set(model.entities.compactMap { $0.name })
        XCTAssertTrue(names.contains("MigrationRecord"))
        for name in ["InstalledApp", "InstalledExtension", "Source", "StoreApp", "RefreshAttempt", "Team", "AppID"] {
            XCTAssertTrue(names.contains(name), "v2 缺少实体 \(name)")
        }
        let installedApp = try XCTUnwrap(model.entitiesByName["InstalledApp"])
        for attribute in ["bundleIdentifier", "name", "version", "buildNumber",
                          "installedDate", "refreshedDate", "isActive", "target"] {
            XCTAssertNotNil(installedApp.attributesByName[attribute], "InstalledApp 缺少属性 \(attribute)")
        }
        XCTAssertNotNil(installedApp.relationshipsByName["appExtensions"])
        XCTAssertNotNil(installedApp.relationshipsByName["refreshAttempts"])
        let refreshAttempt = try XCTUnwrap(model.entitiesByName["RefreshAttempt"])
        for attribute in ["bundleIdentifier", "date", "succeeded", "errorMessage"] {
            XCTAssertNotNil(refreshAttempt.attributesByName[attribute], "RefreshAttempt 缺少属性 \(attribute)")
        }
    }

    // MARK: - 旧行映射

    func testLegacyRowMapsToInstalledApp() async throws {
        let legacyURL = try tempLegacyStoreURL()
        defer { try? FileManager.default.removeItem(at: legacyURL.deletingLastPathComponent()) }
        try seedLegacyStore(at: legacyURL) { context in
            let app = self.insertLegacyApp(
                in: context,
                bundleIdentifier: "com.example.original",
                resignedBundleIdentifier: "com.example.resigned"
            )
            let ext = NSEntityDescription.insertNewObject(forEntityName: "InstalledExtension", into: context)
            ext.setValue("com.example.original.ext", forKey: "bundleIdentifier")
            ext.setValue("com.example.resigned.ext", forKey: "resignedBundleIdentifier")
            ext.setValue("Example Extension", forKey: "name")
            ext.setValue("1.0", forKey: "version")
            ext.setValue(Date(timeIntervalSince1970: 1_700_000_000), forKey: "installedDate")
            ext.setValue(Date(timeIntervalSince1970: 1_700_100_000), forKey: "refreshedDate")
            ext.setValue(app, forKey: "parentApp")

            let source = NSEntityDescription.insertNewObject(forEntityName: "Source", into: context)
            source.setValue("source-1", forKey: "identifier")
            source.setValue("Example Source", forKey: "name")
            source.setValue(URL(string: "https://example.invalid/apps.json"), forKey: "sourceURL")

            let storeApp = NSEntityDescription.insertNewObject(forEntityName: "StoreApp", into: context)
            storeApp.setValue("com.example.original", forKey: "bundleIdentifier")
            storeApp.setValue("Example", forKey: "name")
            storeApp.setValue("1.0", forKey: "version")
            storeApp.setValue("Example Dev", forKey: "developerName")

            let attempt = NSEntityDescription.insertNewObject(forEntityName: "RefreshAttempt", into: context)
            attempt.setValue("attempt-1", forKey: "identifier")
            attempt.setValue(Date(timeIntervalSince1970: 1_700_200_000), forKey: "date")
            attempt.setValue(true, forKey: "isSuccess")
            attempt.setValue("inAppManual", forKey: "method")

            let team = NSEntityDescription.insertNewObject(forEntityName: "Team", into: context)
            team.setValue("TEAM123", forKey: "identifier")
            team.setValue("Example Team", forKey: "name")

            let appID = NSEntityDescription.insertNewObject(forEntityName: "AppID", into: context)
            appID.setValue("APPID123", forKey: "identifier")
            appID.setValue("com.example.resigned", forKey: "bundleIdentifier")
            appID.setValue(Date(timeIntervalSince1970: 1_700_700_000), forKey: "expirationDate")
            appID.setValue(team, forKey: "team")
        }

        let (suite, suiteName) = ephemeralSuite()
        defer { suite.removePersistentDomain(forName: suiteName) }
        let step = LegacyMigrationStep(
            reader: LegacyStoreReader(storeURL: legacyURL),
            certificateStore: StubCertificateStore(),
            appGroupDefaults: suite,
            standardDefaults: suite
        )
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack, steps: [IdentityMigrationStep(), step])
        let applied = try await runner.runIfNeeded()
        XCTAssertEqual(applied, [1, 2])
        // 幂等：第二次运行跳过已应用步骤，不产生重复行。
        let secondRun = try await runner.runIfNeeded()
        XCTAssertEqual(secondRun, [])

        let report = try XCTUnwrap(step.lastReport)
        XCTAssertTrue(report.legacyStoreFound)
        XCTAssertEqual(report.migratedInstalledApps, 1)
        XCTAssertEqual(report.migratedExtensions, 1)
        XCTAssertEqual(report.migratedSources, 1)
        XCTAssertEqual(report.migratedStoreApps, 1)
        XCTAssertEqual(report.migratedRefreshAttempts, 1)
        XCTAssertEqual(report.migratedTeams, 1)
        XCTAssertEqual(report.migratedAppIDs, 1)
        XCTAssertEqual(report.skippedRows, 0)

        let apps = try fetchRows(entityName: "InstalledApp", in: stack)
        XCTAssertEqual(apps.count, 1)
        let app = try XCTUnwrap(apps.first)
        XCTAssertEqual(app.value(forKey: "bundleIdentifier") as? String, "com.example.resigned")
        XCTAssertEqual(app.value(forKey: "originalBundleIdentifier") as? String, "com.example.original")
        XCTAssertEqual(app.value(forKey: "name") as? String, "Example")
        XCTAssertEqual(app.value(forKey: "version") as? String, "1.0")
        XCTAssertEqual(app.value(forKey: "buildNumber") as? String, "42")
        XCTAssertEqual(app.value(forKey: "installedDate") as? Date, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(app.value(forKey: "refreshedDate") as? Date, Date(timeIntervalSince1970: 1_700_100_000))
        XCTAssertEqual(app.value(forKey: "isActive") as? Bool, true)
        XCTAssertEqual(app.value(forKey: "target") as? String, "sideloaded")

        let extensions = try fetchRows(entityName: "InstalledExtension", in: stack)
        XCTAssertEqual(extensions.count, 1)
        XCTAssertEqual(extensions.first?.value(forKey: "bundleIdentifier") as? String, "com.example.resigned.ext")
        XCTAssertEqual(extensions.first?.value(forKey: "parentBundleIdentifier") as? String, "com.example.resigned")
        XCTAssertNotNil(extensions.first?.value(forKey: "parentApp") as? NSManagedObject)

        let sources = try fetchRows(entityName: "Source", in: stack)
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources.first?.value(forKey: "sourceURL") as? URL, URL(string: "https://example.invalid/apps.json"))

        let storeApps = try fetchRows(entityName: "StoreApp", in: stack)
        XCTAssertEqual(storeApps.count, 1)
        XCTAssertEqual(storeApps.first?.value(forKey: "developerName") as? String, "Example Dev")

        let attempts = try fetchRows(entityName: "RefreshAttempt", in: stack)
        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(attempts.first?.value(forKey: "bundleIdentifier") as? String, "")
        XCTAssertEqual(attempts.first?.value(forKey: "succeeded") as? Bool, true)
        XCTAssertEqual(attempts.first?.value(forKey: "method") as? String, "inAppManual")

        let teams = try fetchRows(entityName: "Team", in: stack)
        XCTAssertEqual(teams.count, 1)
        XCTAssertEqual(teams.first?.value(forKey: "identifier") as? String, "TEAM123")

        let appIDs = try fetchRows(entityName: "AppID", in: stack)
        XCTAssertEqual(appIDs.count, 1)
        XCTAssertEqual(appIDs.first?.value(forKey: "teamIdentifier") as? String, "TEAM123")
    }

    // MARK: - 非法 bundle ID 与缺失旧库

    func testHostileBundleIDSkipped() async throws {
        let legacyURL = try tempLegacyStoreURL()
        defer { try? FileManager.default.removeItem(at: legacyURL.deletingLastPathComponent()) }
        try seedLegacyStore(at: legacyURL) { context in
            _ = self.insertLegacyApp(
                in: context,
                bundleIdentifier: "com.example.good",
                resignedBundleIdentifier: "com.example.good"
            )
            _ = self.insertLegacyApp(
                in: context,
                bundleIdentifier: "com.example.evil",
                resignedBundleIdentifier: "../evil"
            )
            _ = self.insertLegacyApp(
                in: context,
                bundleIdentifier: "com..bad//x",
                resignedBundleIdentifier: "com.example.bad"
            )
        }

        let (suite, suiteName) = ephemeralSuite()
        defer { suite.removePersistentDomain(forName: suiteName) }
        let step = LegacyMigrationStep(
            reader: LegacyStoreReader(storeURL: legacyURL),
            certificateStore: StubCertificateStore(),
            appGroupDefaults: suite,
            standardDefaults: suite
        )
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack, steps: [IdentityMigrationStep(), step])
        let applied = try await runner.runIfNeeded()
        XCTAssertEqual(applied, [1, 2])

        let report = try XCTUnwrap(step.lastReport)
        XCTAssertEqual(report.migratedInstalledApps, 1)
        XCTAssertEqual(report.skippedRows, 2)

        let apps = try fetchRows(entityName: "InstalledApp", in: stack)
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps.first?.value(forKey: "bundleIdentifier") as? String, "com.example.good")
    }

    func testMissingLegacyStoreIsNoop() async throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreMigrationTests-\(UUID().uuidString)")
            .appendingPathComponent("SideStore.sqlite")
        let (suite, suiteName) = ephemeralSuite()
        defer { suite.removePersistentDomain(forName: suiteName) }
        let step = LegacyMigrationStep(
            reader: LegacyStoreReader(storeURL: missingURL),
            certificateStore: StubCertificateStore(),
            appGroupDefaults: suite,
            standardDefaults: suite
        )
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack, steps: [IdentityMigrationStep(), step])
        let applied = try await runner.runIfNeeded()
        XCTAssertEqual(applied, [1, 2])

        let report = try XCTUnwrap(step.lastReport)
        XCTAssertFalse(report.legacyStoreFound)
        XCTAssertEqual(report.migratedInstalledApps, 0)
        XCTAssertEqual(report.skippedRows, 0)
        XCTAssertEqual(try fetchRows(entityName: "InstalledApp", in: stack).count, 0)
    }

    // MARK: - recordInstallation

    func testRecordInstallationUpserts() async throws {
        let stack = try DatabaseStack(inMemory: true)
        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        let secondDate = Date(timeIntervalSince1970: 1_700_100_000)
        let expiry = Date(timeIntervalSince1970: 1_700_700_000)
        try await stack.recordInstallation(InstallationRecord(
            taskIdentifier: "task-1",
            bundleIdentifier: "com.example.app",
            target: .sideloaded,
            installedAt: firstDate,
            certificateExpiryDate: expiry
        ))
        try await stack.recordInstallation(InstallationRecord(
            taskIdentifier: "task-2",
            bundleIdentifier: "com.example.app",
            target: .sideloaded,
            installedAt: secondDate
        ))

        let rows = try fetchRows(entityName: "InstalledApp", in: stack)
        XCTAssertEqual(rows.count, 1, "重复记录不得产生重复行")
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.value(forKey: "installedDate") as? Date, firstDate)
        XCTAssertEqual(row.value(forKey: "refreshedDate") as? Date, secondDate)
        XCTAssertEqual(row.value(forKey: "expirationDate") as? Date, expiry)
        XCTAssertEqual(row.value(forKey: "target") as? String, "sideloaded")
    }

    func testRecordInstallationRejectsHostileBundleID() async throws {
        let stack = try DatabaseStack(inMemory: true)
        do {
            try await stack.recordInstallation(InstallationRecord(
                taskIdentifier: "task-1",
                bundleIdentifier: "../evil",
                target: .sideloaded,
                installedAt: Date()
            ))
            XCTFail("非法 bundle ID 应当被拒绝")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
        XCTAssertEqual(try fetchRows(entityName: "InstalledApp", in: stack).count, 0)
    }

    // MARK: - 证书迁移

    func testCertificateMigrationImportsAndDeletesPlaintext() async throws {
        let (suite, suiteName) = ephemeralSuite()
        defer { suite.removePersistentDomain(forName: suiteName) }
        let (standardSuite, standardSuiteName) = ephemeralSuite()
        defer { standardSuite.removePersistentDomain(forName: standardSuiteName) }
        let p12 = Data([0x30, 0x82, 0x01, 0x00])
        suite.set(p12, forKey: "LCCertificateData")
        suite.set("p12-password", forKey: "LCCertificatePassword")
        standardSuite.set("p12-password", forKey: "LCCertificatePassword")
        suite.set("TEAM123", forKey: "LCCertificateTeamId")

        let stub = StubCertificateStore()
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreMigrationTests-\(UUID().uuidString)")
            .appendingPathComponent("SideStore.sqlite")
        let step = LegacyMigrationStep(
            reader: LegacyStoreReader(storeURL: missingURL),
            certificateStore: stub,
            appGroupDefaults: suite,
            standardDefaults: standardSuite
        )
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack, steps: [IdentityMigrationStep(), step])
        let applied = try await runner.runIfNeeded()
        XCTAssertEqual(applied, [1, 2])

        XCTAssertEqual(stub.saved.count, 1)
        XCTAssertEqual(stub.saved.first?.data, p12)
        XCTAssertEqual(stub.saved.first?.password, "p12-password")
        XCTAssertEqual(stub.saved.first?.identifier, "TEAM123")
        // 导入成功后两处明文全部删除，只留“已导入”布尔值。
        XCTAssertNil(suite.data(forKey: "LCCertificateData"))
        XCTAssertNil(suite.string(forKey: "LCCertificatePassword"))
        XCTAssertNil(standardSuite.string(forKey: "LCCertificatePassword"))
        XCTAssertTrue(suite.bool(forKey: "LCCertificateMigrated"))
        XCTAssertTrue(try XCTUnwrap(step.lastReport).certificateImported)
    }

    func testCertificateMigrationNoopWithoutKeys() async throws {
        let (suite, suiteName) = ephemeralSuite()
        defer { suite.removePersistentDomain(forName: suiteName) }
        let stub = StubCertificateStore()
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreMigrationTests-\(UUID().uuidString)")
            .appendingPathComponent("SideStore.sqlite")
        let step = LegacyMigrationStep(
            reader: LegacyStoreReader(storeURL: missingURL),
            certificateStore: stub,
            appGroupDefaults: suite,
            standardDefaults: suite
        )
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack, steps: [IdentityMigrationStep(), step])
        let applied = try await runner.runIfNeeded()
        XCTAssertEqual(applied, [1, 2])
        XCTAssertEqual(stub.saved.count, 0)
        XCTAssertFalse(try XCTUnwrap(step.lastReport).certificateImported)
    }

    func testCertificateMigrationFailsLoudWithoutStore() async throws {
        let (suite, suiteName) = ephemeralSuite()
        defer { suite.removePersistentDomain(forName: suiteName) }
        suite.set(Data([0x30, 0x82]), forKey: "LCCertificateData")
        suite.set("p12-password", forKey: "LCCertificatePassword")
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreMigrationTests-\(UUID().uuidString)")
            .appendingPathComponent("SideStore.sqlite")
        // 未接入 CertificateStore：有明文证书必须大声失败，明文原样保留。
        let step = LegacyMigrationStep(
            reader: LegacyStoreReader(storeURL: missingURL),
            certificateStore: nil,
            appGroupDefaults: suite,
            standardDefaults: suite
        )
        let stack = try DatabaseStack(inMemory: true)
        let runner = MigrationRunner(stack: stack, steps: [IdentityMigrationStep(), step])
        do {
            _ = try await runner.runIfNeeded()
            XCTFail("未接入证书存储时应当失败")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "migration")
        }
        XCTAssertNotNil(suite.data(forKey: "LCCertificateData"))
        XCTAssertEqual(try runner.appliedVersions(), [1], "失败的步骤不得记录版本")
    }
}
