import XCTest
@testable import LiveStore

/// Wave 4 单元测试：安装管线与持久化任务管理器。
///
/// 全部桩实现都定义在本文件内；桩只实现协议所需的最小行为，
/// 不支持的操作明确抛错，不伪装成功。
/// 测试只写临时目录（`FileManager.temporaryDirectory` 下的唯一子目录），
/// 不碰 App Group 容器与真实数据库（数据库用内存模式）。
final class InstallationTests: XCTestCase {

    private var tempDirs: [URL] = []

    override func tearDown() {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    // MARK: - Guest 安装端到端

    func testGuestInstallEndToEnd() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(appsDir: appsDir, stagingRoot: stagingRoot, taskManager: taskManager)

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        let record = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))

        XCTAssertEqual(record.bundleIdentifier, "com.example.testguest")
        XCTAssertEqual(record.target, .guest)
        XCTAssertNil(record.profileExpirationDate)
        // .app 已落到应用目录，且 Info.plist 的 Bundle ID 与记录一致。
        let installedApp = appsDir.appendingPathComponent("com.example.testguest.app", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedApp.path))
        let plist = try readPlist(at: installedApp.appendingPathComponent("Info.plist"))
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.example.testguest")
        // 任务已完成，记录的任务标识与之对应。
        let tasks = await taskManager.allTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks.first?.status, .completed)
        XCTAssertEqual(record.taskIdentifier, tasks.first?.id.uuidString)
    }

    // MARK: - P8-016：Guest 导入自动指定默认容器

    func testGuestInstallAssignsDefaultContainer() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(appsDir: appsDir, stagingRoot: stagingRoot, taskManager: taskManager)

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))

        // LCAppInfo.plist 已写入且指定了容器（引导层靠它定位
        // bundle 与数据目录）。
        let installedApp = appsDir.appendingPathComponent("com.example.testguest.app", isDirectory: true)
        let appInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        let entries = try XCTUnwrap(appInfo["LCContainers"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1)
        let folderName = try XCTUnwrap(entries.first?["folderName"] as? String)
        XCTAssertEqual(entries.first?["name"] as? String, "TestApp")
        XCTAssertEqual(appInfo["LCDataUUID"] as? String, folderName)
        XCTAssertNotNil(appInfo["installationDate"] as? Date)
        // 容器目录在应用目录同级 Data/Application/<uuid>，带
        // LCContainerInfo.plist（appIdentifier 提示 + 真实钥匙串组）。
        let containerDir = root.appendingPathComponent("Data/Application/\(folderName)", isDirectory: true)
        let containerInfo = try readPlist(at: containerDir.appendingPathComponent("LCContainerInfo.plist"))
        XCTAssertEqual(containerInfo["appIdentifier"] as? String, "com.example.testguest")
        XCTAssertEqual(containerInfo["name"] as? String, "TestApp")
        let groupId = try XCTUnwrap(containerInfo["keychainGroupId"] as? Int)
        XCTAssertTrue((0..<GuestContainerProvisioner.keychainAccessGroupCount).contains(groupId))
        XCTAssertEqual(containerInfo["isolateAppGroup"] as? Bool, false)
        XCTAssertEqual(containerInfo["spoofIdentifierForVendor"] as? Bool, false)
    }

    func testGuestReinstallKeepsExistingContainerAndData() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(appsDir: appsDir, stagingRoot: stagingRoot, taskManager: taskManager)

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
        let installedApp = appsDir.appendingPathComponent("com.example.testguest.app", isDirectory: true)
        let firstAppInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        let firstEntries = try XCTUnwrap(firstAppInfo["LCContainers"] as? [[String: Any]])
        let folderName = try XCTUnwrap(firstEntries.first?["folderName"] as? String)
        // 容器里放一份用户数据，并给应用一个每应用设置。
        let containerDir = root.appendingPathComponent("Data/Application/\(folderName)", isDirectory: true)
        try "user-data".write(
            to: containerDir.appendingPathComponent("data.txt"),
            atomically: true, encoding: .utf8
        )
        var editedAppInfo = firstAppInfo
        editedAppInfo["isHidden"] = true
        let editedData = try PropertyListSerialization.data(
            fromPropertyList: editedAppInfo, format: .binary, options: 0
        )
        try editedData.write(to: installedApp.appendingPathComponent("LCAppInfo.plist"), options: [.atomic])

        // 覆盖安装同一应用：不重复建容器、不丢数据与设置。
        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
        let secondAppInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        let secondEntries = try XCTUnwrap(secondAppInfo["LCContainers"] as? [[String: Any]])
        XCTAssertEqual(secondEntries.count, 1)
        XCTAssertEqual(secondEntries.first?["folderName"] as? String, folderName)
        XCTAssertEqual(secondAppInfo["LCDataUUID"] as? String, folderName)
        XCTAssertEqual(secondAppInfo["isHidden"] as? Bool, true)
        XCTAssertEqual(
            try String(contentsOf: containerDir.appendingPathComponent("data.txt"), encoding: .utf8),
            "user-data"
        )
        let containerFolders = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("Data/Application").path
        )
        XCTAssertEqual(containerFolders, [folderName])
    }

    // MARK: - P8-040：覆盖安装丢弃旧 patch 版本号

    func testGuestReinstallDropsPatchRevisionSoNewExecutableIsRepatched() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(appsDir: appsDir, stagingRoot: stagingRoot, taskManager: taskManager)

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
        let installedApp = appsDir.appendingPathComponent("com.example.testguest.app", isDirectory: true)
        // 旧版已 patch：LCAppInfo 带 LCPatchRevision=7 与衍生键。
        var firstAppInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        firstAppInfo["LCPatchRevision"] = 7
        firstAppInfo["LCTweakLoaderCantInject"] = true
        firstAppInfo["segCountMismatch"] = true
        firstAppInfo["isHidden"] = true
        let firstData = try PropertyListSerialization.data(
            fromPropertyList: firstAppInfo, format: .binary, options: 0
        )
        try firstData.write(to: installedApp.appendingPathComponent("LCAppInfo.plist"), options: [.atomic])

        // 覆盖安装新包：容器与隐藏保留，但 patch 版本号必须丢弃，
        // 否则启动时 patchExecAndSignIfNeed 跳过 patch，新可执行
        // 文件仍是 MH_EXECUTE，dlopen 报 cannot dlopen a main executable。
        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
        let secondAppInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        XCTAssertNil(secondAppInfo["LCPatchRevision"])
        XCTAssertNil(secondAppInfo["LCTweakLoaderCantInject"])
        XCTAssertNil(secondAppInfo["segCountMismatch"])
        XCTAssertEqual(secondAppInfo["isHidden"] as? Bool, true)
        let secondEntries = try XCTUnwrap(secondAppInfo["LCContainers"] as? [[String: Any]])
        XCTAssertEqual(secondEntries.count, 1)
    }

    // MARK: - 覆盖隐藏 / 锁定应用验证门（P8-018 缺口）

    /// 先装一版并标记隐藏，再以给定验证结果覆盖安装；
    /// 返回 (服务, 已装 bundle, IPA)。
    private func installHiddenGuest(
        authenticator: FakeInstallAuthenticator
    ) async throws -> (InstallationServiceImpl, URL, URL) {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(
            appsDir: appsDir, stagingRoot: stagingRoot,
            taskManager: taskManager, authenticator: authenticator
        )
        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
        let installedApp = appsDir.appendingPathComponent("com.example.testguest.app", isDirectory: true)
        var appInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        appInfo["isHidden"] = true
        appInfo["isLocked"] = true
        let data = try PropertyListSerialization.data(
            fromPropertyList: appInfo, format: .binary, options: 0
        )
        try data.write(to: installedApp.appendingPathComponent("LCAppInfo.plist"), options: [.atomic])
        // 旧版标记文件：覆盖被拒时必须原样保留。
        try "old-version".write(
            to: installedApp.appendingPathComponent("marker.txt"),
            atomically: true, encoding: .utf8
        )
        return (service, installedApp, ipaURL)
    }

    func testOverwriteHiddenGuestCancelledKeepsOldBundle() async throws {
        let authenticator = FakeInstallAuthenticator([.cancelled])
        let (service, installedApp, ipaURL) = try await installHiddenGuest(
            authenticator: authenticator
        )

        do {
            _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
            XCTFail("验证取消应拒绝覆盖隐藏应用")
        } catch is AppError {
            // 期望路径。
        }
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertEqual(
            try String(contentsOf: installedApp.appendingPathComponent("marker.txt"), encoding: .utf8),
            "old-version"
        )
        let appInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        XCTAssertEqual(appInfo["isHidden"] as? Bool, true)
    }

    func testOverwriteHiddenGuestFailedKeepsOldBundle() async throws {
        let authenticator = FakeInstallAuthenticator([.failed("no match")])
        let (service, installedApp, ipaURL) = try await installHiddenGuest(
            authenticator: authenticator
        )

        do {
            _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
            XCTFail("验证失败应拒绝覆盖隐藏应用")
        } catch is AppError {
            // 期望路径。
        }
        XCTAssertEqual(authenticator.callCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: installedApp.appendingPathComponent("marker.txt").path
        ))
    }

    func testOverwriteHiddenGuestAuthenticatedKeepsHiddenAndLocked() async throws {
        let authenticator = FakeInstallAuthenticator([.authenticated])
        let (service, installedApp, ipaURL) = try await installHiddenGuest(
            authenticator: authenticator
        )

        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))

        XCTAssertEqual(authenticator.callCount, 1)
        // 新包不带标记时旧版隐藏 / 锁定不因覆盖丢失。
        let appInfo = try readPlist(at: installedApp.appendingPathComponent("LCAppInfo.plist"))
        XCTAssertEqual(appInfo["isHidden"] as? Bool, true)
        XCTAssertEqual(appInfo["isLocked"] as? Bool, true)
    }

    func testFreshGuestInstallSkipsAuthentication() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let authenticator = FakeInstallAuthenticator([])
        let service = try makeService(
            appsDir: appsDir, stagingRoot: stagingRoot,
            taskManager: taskManager, authenticator: authenticator
        )

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))

        XCTAssertEqual(authenticator.callCount, 0)
    }

    // MARK: - 非法 Bundle ID 拒绝

    func testInstallRejectsHostileBundleID() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(appsDir: appsDir, stagingRoot: stagingRoot, taskManager: taskManager)

        let ipaURL = try makeTestIPA(bundleID: "../evil")
        do {
            _ = try await service.install(InstallationRequest(sourceURL: ipaURL, target: .guest))
            XCTFail("应拒绝非法 Bundle ID")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
        }
        // 恶意路径未落盘，任务已标记失败。
        XCTAssertFalse(FileManager.default.fileExists(atPath: appsDir.appendingPathComponent("evil.app").path))
        let tasks = await taskManager.allTasks()
        XCTAssertEqual(tasks.first?.status, .failed)
        XCTAssertEqual(tasks.first?.errorCode, "validation")
    }

    // MARK: - ID 签名安装：无证书 → 账号缺失

    func testSideloadedInstallWithoutCertificateThrowsAccountRequired() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(
            appsDir: appsDir,
            stagingRoot: stagingRoot,
            taskManager: taskManager,
            certificateService: StubCertificateService(certificates: []),
            networkProvider: nil
        )

        let ipaURL = try makeTestIPA(bundleID: "com.example.testside")
        do {
            _ = try await service.install(InstallationRequest(
                sourceURL: ipaURL,
                target: .sideloaded,
                signingOptions: SigningOptions()
            ))
            XCTFail("无证书时应拒绝侧载安装")
        } catch let error as AppError {
            XCTAssertTrue(error.message.contains("证书") || error.message.lowercased().contains("certificate"))
        }
    }

    // MARK: - ID 签名安装：无设备连接 → Phase 4 报错

    func testSideloadedInstallWithoutDeviceProviderThrowsPhase4Error() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let service = try makeService(
            appsDir: appsDir,
            stagingRoot: stagingRoot,
            taskManager: taskManager,
            certificateService: StubCertificateService(certificates: [validTestCertificate()]),
            networkProvider: nil
        )

        let ipaURL = try makeTestIPA(bundleID: "com.example.testside")
        do {
            _ = try await service.install(InstallationRequest(
                sourceURL: ipaURL,
                target: .sideloaded,
                signingOptions: SigningOptions()
            ))
            XCTFail("无设备连接时应拒绝侧载安装")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "network")
            XCTAssertTrue(
                error.message.contains("设备")
                    || error.message.lowercased().contains("device")
            )
        }
    }

    // MARK: - ID 签名安装：经 Provider 的设备步成功

    func testSideloadedInstallWithProviderSucceeds() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let provider = StubNetworkProvider()
        let service = try makeService(
            appsDir: appsDir,
            stagingRoot: stagingRoot,
            taskManager: taskManager,
            certificateService: StubCertificateService(certificates: [validTestCertificate()]),
            networkProvider: provider
        )

        let ipaURL = try makeTestIPA(bundleID: "com.example.testside")
        let record = try await service.install(InstallationRequest(
            sourceURL: ipaURL,
            target: .sideloaded,
            signingOptions: SigningOptions()
        ))

        XCTAssertEqual(record.bundleIdentifier, "com.example.testside")
        XCTAssertEqual(record.target, .sideloaded)
        // 签名产物无内嵌描述文件（桩只复制 IPA）：过期日
        // 如实未知，绝不用证书到期日冒充剩余天数。
        XCTAssertNil(record.profileExpirationDate)
        XCTAssertTrue(provider.executedRequests.contains { $0.command == "installIpa" })
        XCTAssertTrue(provider.executedRequests.contains { $0.command == "isAppInstalled" })
    }

    // MARK: - ID 签名安装：剩余天数按描述文件过期日，不按证书

    /// 回归（srv 真机：ID 签应用显示剩余 364 天）：
    /// 证书到期约 364 天、描述文件 ExpirationDate 约
    /// 7 天时，安装记录与数据库过期日必须取描述文件
    /// 的 7 天，列表才显示约 7 天而非 364 天。
    func testSideloadedInstallRecordsProfileExpiryNotCertificateExpiry() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let database = try DatabaseStack(inMemory: true)
        let certificateExpiry = Date().addingTimeInterval(364 * 24 * 3600)
        let service = InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: StubSigningEngine(),
            certificateService: StubCertificateService(certificates: [
                CertificateRecord(
                    id: "test-cert-364",
                    name: "Test Certificate",
                    teamIdentifier: "TESTTEAMID",
                    expiryDate: certificateExpiry,
                    isActive: true,
                    isRevoked: false
                ),
            ]),
            database: database,
            taskManager: taskManager,
            networkProvider: StubNetworkProvider(),
            appsDirectory: appsDir,
            stagingRoot: stagingRoot
        )

        // 签名产物（桩复制输入 IPA）内嵌描述文件：
        // ExpirationDate 为 7 天后（免费账号口径）。
        let profileExpiry = Date().addingTimeInterval(7 * 24 * 3600 + 3600)
        let profileData = try PropertyListSerialization.data(
            fromPropertyList: [
                "UUID": "00000000-0000-0000-0000-000000000002",
                "Name": "iOS Team Provisioning Profile: com.example.testside",
                "CreationDate": Date(),
                "ExpirationDate": profileExpiry,
                "Entitlements": [
                    "application-identifier": "TESTTEAMID.com.example.testside"
                ],
            ] as [String: Any],
            format: .xml,
            options: 0
        )
        let ipaURL = try makeTestIPA(bundleID: "com.example.testside", extraEntries: [
            ("Payload/TestApp.app/embedded.mobileprovision", profileData),
        ])
        let record = try await service.install(InstallationRequest(
            sourceURL: ipaURL,
            target: .sideloaded,
            signingOptions: SigningOptions()
        ))

        // 记录与落盘行都取描述文件过期日（约 7 天），
        // 不是证书到期日（364 天）。
        XCTAssertEqual(
            record.profileExpirationDate?.timeIntervalSince1970 ?? 0,
            profileExpiry.timeIntervalSince1970, accuracy: 2
        )
        let stored = try await database.installedAppRecord(
            bundleID: "com.example.testside"
        )
        XCTAssertEqual(
            stored?.expirationDate?.timeIntervalSince1970 ?? 0,
            profileExpiry.timeIntervalSince1970, accuracy: 2
        )
        let days = Calendar.current.dateComponents(
            [.day], from: Date(),
            to: try XCTUnwrap(stored?.expirationDate)
        ).day ?? -1
        XCTAssertEqual(days, 7)
    }

    // MARK: - 并行下载、排队装机（P8-060）

    private func makeQueueService(
        signingEngine: StubSigningEngine,
        networkProvider: StubNetworkProvider = StubNetworkProvider(),
        root: URL
    ) throws -> InstallationServiceImpl {
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let database = try DatabaseStack(inMemory: true)
        return InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: signingEngine,
            certificateService: StubCertificateService(certificates: [validTestCertificate()]),
            database: database,
            taskManager: taskManager,
            networkProvider: networkProvider,
            appsDirectory: appsDir,
            stagingRoot: stagingRoot
        )
    }

    // MARK: - 自动回环下载推迟挂点

    /// 挂点在设备请求前调用：挂点执行时设备请求尚未发出，
    /// 挂点成功后安装照常完成。
    func testBeforeSideloadDeviceInstallHookRunsBeforeDeviceRequest() async throws {
        let networkProvider = StubNetworkProvider()
        let service = try makeQueueService(
            signingEngine: StubSigningEngine(),
            networkProvider: networkProvider, root: try makeTempDir()
        )
        final class HookBox: @unchecked Sendable {
            var callCount = 0
            var requestsAtCall: Int?
        }
        let hookBox = HookBox()
        await service.setBeforeSideloadDeviceInstallHandler {
            hookBox.callCount += 1
            hookBox.requestsAtCall = networkProvider
                .executedRequests.count
        }
        let ipa = try makeTestIPA(bundleID: "com.example.hook-ok")
        let record = try await service.install(InstallationRequest(
            sourceURL: ipa, target: .sideloaded,
            signingOptions: SigningOptions()
        ))
        XCTAssertEqual(record.bundleIdentifier, "com.example.hook-ok")
        XCTAssertEqual(hookBox.callCount, 1)
        XCTAssertEqual(hookBox.requestsAtCall, 0)
        XCTAssertTrue(networkProvider.executedRequests.contains {
            $0.command == "installIpa"
        })
    }

    /// 挂点抛错（开回环未确认）：安装诚实失败，设备请求不发。
    func testBeforeSideloadDeviceInstallHookFailureSkipsDeviceRequest() async throws {
        let networkProvider = StubNetworkProvider()
        let service = try makeQueueService(
            signingEngine: StubSigningEngine(),
            networkProvider: networkProvider, root: try makeTempDir()
        )
        await service.setBeforeSideloadDeviceInstallHandler {
            throw AppError.network(reason: "hook failed")
        }
        let ipa = try makeTestIPA(bundleID: "com.example.hook-fail")
        do {
            _ = try await service.install(InstallationRequest(
                sourceURL: ipa, target: .sideloaded,
                signingOptions: SigningOptions()
            ))
            XCTFail("挂点抛错时安装必须失败")
        } catch {
            // 预期失败：下方断言设备请求未发。
        }
        XCTAssertFalse(networkProvider.executedRequests.contains {
            $0.command == "installIpa"
        })
    }

    /// 第二次安装的前半段（下载/签名）与第一次并行跑，
    /// 装机段才排队：两次签名重叠，两次装机不重叠。
    func testSecondInstallDownloadsInParallelButInstallsSerially() async throws {
        let signingEngine = StubSigningEngine()
        signingEngine.signDelayNanoseconds = 1_000_000_000
        let networkProvider = StubNetworkProvider()
        networkProvider.installDelayNanoseconds = 500_000_000
        let service = try makeQueueService(
            signingEngine: signingEngine, networkProvider: networkProvider, root: try makeTempDir()
        )
        let ipaA = try makeTestIPA(bundleID: "com.example.queue-a")
        let ipaB = try makeTestIPA(bundleID: "com.example.queue-b")
        let taskA = Task {
            try await service.install(InstallationRequest(
                sourceURL: ipaA, target: .sideloaded, signingOptions: SigningOptions()
            ))
        }
        // 等第一次安装确实进了签名（1 秒拖慢），第二次调用
        // 才确定落在第一次进行中；固定 sleep 会掩盖时序问题。
        let deadline = Date().addingTimeInterval(5)
        while signingEngine.signStartedCount == 0 {
            if Date() > deadline { XCTFail("第一次安装未进签名"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let recordB = try await service.install(InstallationRequest(
            sourceURL: ipaB, target: .sideloaded, signingOptions: SigningOptions()
        ))
        let recordA = try await taskA.value
        XCTAssertEqual(recordA.bundleIdentifier, "com.example.queue-a")
        XCTAssertEqual(recordB.bundleIdentifier, "com.example.queue-b")
        XCTAssertEqual(signingEngine.signWindows.count, 2)
        // 前半段并行：第二次签名在第一次签名结束之前就开始了。
        XCTAssertTrue(signingEngine.signWindows[1].start < signingEngine.signWindows[0].end)
        XCTAssertEqual(networkProvider.installWindows.count, 2)
        // 装机段串行：第二次装机在第一次装机结束之后才开始。
        XCTAssertTrue(networkProvider.installWindows[1].start >= networkProvider.installWindows[0].end)
    }

    /// 排队标签（P8-050）：第二次安装在装机槽外排队时，
    /// queuedBundleIdentifiers 含它的 bundle ID，正在装机的
    /// 那次不在其中；第一次装机结束后（第二次轮到）集合清空。
    func testQueuedBundleIdentifiersTracksSlotWaiters() async throws {
        let signingEngine = StubSigningEngine()
        signingEngine.signDelayNanoseconds = 1_000_000_000
        let networkProvider = StubNetworkProvider()
        networkProvider.installDelayNanoseconds = 3_000_000_000
        let service = try makeQueueService(
            signingEngine: signingEngine, networkProvider: networkProvider, root: try makeTempDir()
        )
        let ipaA = try makeTestIPA(bundleID: "com.example.queue-a")
        let ipaB = try makeTestIPA(bundleID: "com.example.queue-b")
        let taskA = Task {
            try await service.install(InstallationRequest(
                sourceURL: ipaA, target: .sideloaded, signingOptions: SigningOptions()
            ))
        }
        let deadline = Date().addingTimeInterval(5)
        while signingEngine.signStartedCount == 0 {
            if Date() > deadline { XCTFail("第一次安装未进签名"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let taskB = Task {
            try await service.install(InstallationRequest(
                sourceURL: ipaB, target: .sideloaded, signingOptions: SigningOptions()
            ))
        }
        // 等 B 确实排进装机槽队列：集合含 B 不含 A。每段
        // 等待独立计时，CI 负载下不共用一个总时限。
        let queueDeadline = Date().addingTimeInterval(15)
        while await service.queuedBundleIdentifiers.isEmpty {
            if Date() > queueDeadline { XCTFail("第二次安装未进装机队列"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let queued = await service.queuedBundleIdentifiers
        XCTAssertEqual(queued, ["com.example.queue-b"])
        // A 完成后 B 轮到装机，队列清空；两条都装完。
        let recordA = try await taskA.value
        XCTAssertEqual(recordA.bundleIdentifier, "com.example.queue-a")
        let queuedAfterA = await service.queuedBundleIdentifiers
        XCTAssertTrue(queuedAfterA.isEmpty)
        let recordB = try await taskB.value
        XCTAssertEqual(recordB.bundleIdentifier, "com.example.queue-b")
    }

    /// 排队变化回调（P8-050）：入队时报含 B 的集合，B 轮到
    /// 装机时报空集合；取消排队中的安装同样报空集合。
    func testQueuedInstallsChangedHandlerEmitsOnEnqueueAndPromotion() async throws {
        actor EmittedSets {
            var sets: [Set<String>] = []
            func append(_ set: Set<String>) { sets.append(set) }
        }
        let signingEngine = StubSigningEngine()
        signingEngine.signDelayNanoseconds = 1_000_000_000
        let networkProvider = StubNetworkProvider()
        networkProvider.installDelayNanoseconds = 3_000_000_000
        let service = try makeQueueService(
            signingEngine: signingEngine, networkProvider: networkProvider, root: try makeTempDir()
        )
        let emitted = EmittedSets()
        await service.setQueuedInstallsChangedHandler { queued in
            Task { await emitted.append(queued) }
        }
        let ipaA = try makeTestIPA(bundleID: "com.example.queue-a")
        let ipaB = try makeTestIPA(bundleID: "com.example.queue-b")
        let taskA = Task {
            try await service.install(InstallationRequest(
                sourceURL: ipaA, target: .sideloaded, signingOptions: SigningOptions()
            ))
        }
        let deadline = Date().addingTimeInterval(5)
        while signingEngine.signStartedCount == 0 {
            if Date() > deadline { XCTFail("第一次安装未进签名"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let taskB = Task {
            try await service.install(InstallationRequest(
                sourceURL: ipaB, target: .sideloaded, signingOptions: SigningOptions()
            ))
        }
        // 入队回调：含 B 的集合。每段等待独立计时。
        let enqueueDeadline = Date().addingTimeInterval(15)
        while !(await emitted.sets.contains(["com.example.queue-b"])) {
            if Date() > enqueueDeadline { XCTFail("未收到入队回调"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // A 完成后 B 轮到：空集合回调。
        let recordA = try await taskA.value
        XCTAssertEqual(recordA.bundleIdentifier, "com.example.queue-a")
        let promotionDeadline = Date().addingTimeInterval(15)
        while !(await emitted.sets.contains([])) {
            if Date() > promotionDeadline { XCTFail("未收到轮到回调"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let recordB = try await taskB.value
        XCTAssertEqual(recordB.bundleIdentifier, "com.example.queue-b")
    }

    /// 取消全部：装机中的那次与排队等装机槽的那次都抛取消；
    /// 之后再装一次能正常走完，装机槽没有被卡住。
    func testCancelAllInstallsDropsQueuedInstall() async throws {
        let signingEngine = StubSigningEngine()
        signingEngine.signDelayNanoseconds = 1_000_000_000
        let networkProvider = StubNetworkProvider()
        networkProvider.installDelayNanoseconds = 500_000_000
        let service = try makeQueueService(
            signingEngine: signingEngine, networkProvider: networkProvider, root: try makeTempDir()
        )
        let ipaA = try makeTestIPA(bundleID: "com.example.queue-a")
        let ipaB = try makeTestIPA(bundleID: "com.example.queue-b")
        let ipaC = try makeTestIPA(bundleID: "com.example.queue-c")
        let taskA = Task {
            try await service.install(InstallationRequest(
                sourceURL: ipaA, target: .sideloaded, signingOptions: SigningOptions()
            ))
        }
        let deadline = Date().addingTimeInterval(5)
        while signingEngine.signStartedCount == 0 {
            if Date() > deadline { XCTFail("第一次安装未进签名"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let taskB = Task {
            try await service.install(InstallationRequest(
                sourceURL: ipaB, target: .sideloaded, signingOptions: SigningOptions()
            ))
        }
        // 等 B 确实排进装机槽队列再取消，否则取消会错过它。
        while await service.queuedInstallCount == 0 {
            if Date() > deadline { XCTFail("第二次安装未进装机队列"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await service.cancelAllInstalls()
        do {
            _ = try await taskB.value
            XCTFail("排队等装机的安装应被取消")
        } catch is CancellationError {
            // 预期：排队中的安装被取消。
        }
        do {
            _ = try await taskA.value
            XCTFail("装机中的安装应被取消")
        } catch is CancellationError {
            // 预期：装机中的安装在下一个检查点取消。
        }
        // 装机槽没有卡住：关掉拖慢后再装一次能走完。
        signingEngine.signDelayNanoseconds = 0
        networkProvider.installDelayNanoseconds = 0
        let recordC = try await service.install(InstallationRequest(
            sourceURL: ipaC, target: .sideloaded, signingOptions: SigningOptions()
        ))
        XCTAssertEqual(recordC.bundleIdentifier, "com.example.queue-c")
    }

    /// 存量行修正判定：已知免费团队时，误存的证书到期日
    /// （上次刷新 + 364 天）修正为上次刷新 + 7 天；
    /// 已是 profile 口径（+7 天）、付费团队、团队类型
    /// 未知时一律不动，不猜。
    func testCorrectedLegacyExpirationMatrix() {
        let refreshed = Date()
        let day: TimeInterval = 24 * 3600
        XCTAssertEqual(
            ProfileExpiration.correctedLegacyExpiration(
                expiration: refreshed.addingTimeInterval(364 * day),
                refreshedDate: refreshed, isFreeTeam: true
            )?.timeIntervalSince1970 ?? 0,
            refreshed.addingTimeInterval(7 * day).timeIntervalSince1970,
            accuracy: 1
        )
        XCTAssertNil(ProfileExpiration.correctedLegacyExpiration(
            expiration: refreshed.addingTimeInterval(7 * day),
            refreshedDate: refreshed, isFreeTeam: true
        ))
        XCTAssertNil(ProfileExpiration.correctedLegacyExpiration(
            expiration: refreshed.addingTimeInterval(364 * day),
            refreshedDate: refreshed, isFreeTeam: false
        ))
        XCTAssertNil(ProfileExpiration.correctedLegacyExpiration(
            expiration: refreshed.addingTimeInterval(364 * day),
            refreshedDate: refreshed, isFreeTeam: nil
        ))
        XCTAssertNil(ProfileExpiration.correctedLegacyExpiration(
            expiration: nil, refreshedDate: refreshed, isFreeTeam: true
        ))
    }

    // MARK: - sign 预定制：移除应用扩展

    func testSignRemovesAppExtensions() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let engine = StubSigningEngine()
        let stack = try DatabaseStack(inMemory: true)
        let service = InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: engine,
            certificateService: StubCertificateService(),
            database: stack,
            taskManager: taskManager,
            networkProvider: nil,
            appsDirectory: appsDir,
            stagingRoot: stagingRoot
        )

        let extPlist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.testguest.ext", "CFBundleName": "TestExt"],
            format: .xml,
            options: 0
        )
        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest", extraEntries: [
            ("Payload/TestApp.app/PlugIns/TestExt.appex/Info.plist", extPlist),
            ("Payload/TestApp.app/PlugIns/TestExt.appex/TestExt", Data("fake-ext-binary".utf8)),
            ("Payload/TestApp.app/SC_Info/Manifest.plist", try makeManifestData(paths: [
                "PlugIns/TestExt.appex/TestExt",
                "TestApp",
            ])),
        ])
        var options = SigningOptions()
        options.removeAppExtensions = true
        let signedURL = try await service.sign(ipaURL: ipaURL, options: options)

        // 重打包后的产物里已无扩展条目，清单里也已去掉 PlugIns/ 路径。
        let entries = try TestZip.readEntries(from: signedURL)
        XCTAssertFalse(entries.keys.contains { $0.hasPrefix("Payload/TestApp.app/PlugIns/") })
        let manifestData = try XCTUnwrap(entries["Payload/TestApp.app/SC_Info/Manifest.plist"])
        let manifest = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: manifestData, format: nil) as? [String: Any]
        )
        let paths = try XCTUnwrap(manifest["SinfReplicationPaths"] as? [String])
        XCTAssertFalse(paths.contains { $0.hasPrefix("PlugIns/") })
        XCTAssertTrue(paths.contains("TestApp"))
        // 委托给引擎时开关已清掉，引擎只做签名。
        XCTAssertEqual(engine.receivedOptions.count, 1)
        XCTAssertFalse(engine.receivedOptions[0].removeAppExtensions)
    }

    // MARK: - sign 预定制：改写 Info.plist 缺数据 → 管线自己的精确错误

    func testSignWithCustomizeInfoPlistThrowsPreciseError() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let engine = StubSigningEngine()
        let stack = try DatabaseStack(inMemory: true)
        let service = InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: engine,
            certificateService: StubCertificateService(),
            database: stack,
            taskManager: taskManager,
            networkProvider: nil,
            appsDirectory: appsDir,
            stagingRoot: stagingRoot
        )

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        var options = SigningOptions()
        options.customizeInfoPlist = true
        do {
            _ = try await service.sign(ipaURL: ipaURL, options: options)
            XCTFail("改写 Info.plist 缺数据时应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
            XCTAssertTrue(error.message.contains("Bundle ID"))
        }
        // 根本没委托给引擎：这是管线自己的错误，不是引擎的 throw。
        XCTAssertTrue(engine.receivedOptions.isEmpty)
    }

    // MARK: - sign 预定制：改写 Entitlements 缺数据 → 管线自己的精确错误

    func testSignWithCustomizeEntitlementsThrowsPreciseError() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let engine = StubSigningEngine()
        let stack = try DatabaseStack(inMemory: true)
        let service = InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: engine,
            certificateService: StubCertificateService(),
            database: stack,
            taskManager: taskManager,
            networkProvider: nil,
            appsDirectory: appsDir,
            stagingRoot: stagingRoot
        )

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        var options = SigningOptions()
        options.customizeEntitlements = true
        do {
            _ = try await service.sign(ipaURL: ipaURL, options: options)
            XCTFail("改写 Entitlements 缺数据时应抛错")
        } catch let error as AppError {
            XCTAssertEqual(error.code, "validation")
            XCTAssertTrue(error.message.contains("Entitlements"))
        }
        XCTAssertTrue(engine.receivedOptions.isEmpty)
    }

    // MARK: - sign 预定制：更换图标无图标可用 → 保持原图标，不失败

    func testSignWithReplaceAppIconKeepsOriginalIcon() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let engine = StubSigningEngine()
        let stack = try DatabaseStack(inMemory: true)
        let service = InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: engine,
            certificateService: StubCertificateService(),
            database: stack,
            taskManager: taskManager,
            networkProvider: nil,
            appsDirectory: appsDir,
            stagingRoot: stagingRoot
        )

        let originalIcon = Data("original-icon-bytes".utf8)
        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest", extraEntries: [
            ("Payload/TestApp.app/AppIcon60x60@2x.png", originalIcon),
        ])
        var options = SigningOptions()
        options.replaceAppIcon = true
        let signedURL = try await service.sign(ipaURL: ipaURL, options: options)

        // 安装成功，且原图标原样保留。
        let entries = try TestZip.readEntries(from: signedURL)
        XCTAssertEqual(entries["Payload/TestApp.app/AppIcon60x60@2x.png"], originalIcon)
        XCTAssertEqual(engine.receivedOptions.count, 1)
        XCTAssertFalse(engine.receivedOptions[0].replaceAppIcon)
    }

    // MARK: - sign 无定制开关 → 直接委托引擎

    func testSignWithoutCustomizationFlagsDelegatesDirectly() async throws {
        let root = try makeTempDir()
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("Staging", isDirectory: true)
        let taskManager = PersistentTaskManager(directory: root.appendingPathComponent("Tasks", isDirectory: true))
        let engine = StubSigningEngine()
        let stack = try DatabaseStack(inMemory: true)
        let service = InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: engine,
            certificateService: StubCertificateService(),
            database: stack,
            taskManager: taskManager,
            networkProvider: nil,
            appsDirectory: appsDir,
            stagingRoot: stagingRoot
        )

        let ipaURL = try makeTestIPA(bundleID: "com.example.testguest")
        let signedURL = try await service.sign(ipaURL: ipaURL, options: SigningOptions())

        XCTAssertTrue(FileManager.default.fileExists(atPath: signedURL.path))
        XCTAssertEqual(engine.receivedOptions.count, 1)
        XCTAssertFalse(engine.receivedOptions[0].customizeInfoPlist)
        XCTAssertFalse(engine.receivedOptions[0].customizeEntitlements)
        XCTAssertFalse(engine.receivedOptions[0].removeAppExtensions)
        XCTAssertFalse(engine.receivedOptions[0].replaceAppIcon)
    }

    // MARK: - PersistentTaskManager：重建后任务仍在

    func testPersistentTaskManagerSurvivesReinit() async throws {
        let dir = try makeTempDir()
        let first = PersistentTaskManager(directory: dir)
        let task = await first.submit(type: .install)
        await first.setStatus(id: task.id, status: .running)
        await first.setProgress(id: task.id, progress: 0.5, stage: .installing)

        let second = PersistentTaskManager(directory: dir)
        let restored = await second.task(id: task.id)
        XCTAssertEqual(restored?.status, .running)
        XCTAssertEqual(restored?.progress, 0.5)
        XCTAssertEqual(restored?.stage, .installing)
        XCTAssertEqual(restored?.type, .install)
    }

    // MARK: - PersistentTaskManager：7 天前已完成任务被清理

    func testPersistentTaskManagerPrunesCompletedTasksOlderThan7Days() async throws {
        let dir = try makeTempDir()
        let manager = PersistentTaskManager(directory: dir)
        let oldTask = await manager.submit(type: .download)
        await manager.setSuccess(id: oldTask.id)
        let recentTask = await manager.submit(type: .download)
        await manager.setSuccess(id: recentTask.id)

        // 把旧任务文件的创建时间改到 8 天前（直接改 JSON，不动其它字段）。
        let fileURL = dir.appendingPathComponent(oldTask.id.uuidString).appendingPathExtension("json")
        guard var json = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any] else {
            XCTFail("任务文件不是 JSON 字典")
            return
        }
        json["createdAt"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-8 * 24 * 60 * 60))
        try JSONSerialization.data(withJSONObject: json).write(to: fileURL)

        let reloaded = PersistentTaskManager(directory: dir)
        let oldTaskReloaded = await reloaded.task(id: oldTask.id)
        XCTAssertNil(oldTaskReloaded, "8 天前已完成的任务应被清理")
        let recentTaskReloaded = await reloaded.task(id: recentTask.id)
        XCTAssertNotNil(recentTaskReloaded, "刚完成的任务应保留")
    }

    // MARK: - 辅助

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("livestore-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func validTestCertificate() -> CertificateRecord {
        CertificateRecord(
            id: "test-cert-1",
            name: "Test Certificate",
            teamIdentifier: "TESTTEAMID",
            expiryDate: Date().addingTimeInterval(7 * 24 * 60 * 60),
            isActive: true,
            isRevoked: false
        )
    }

    private func makeService(
        appsDir: URL,
        stagingRoot: URL,
        taskManager: TaskManager,
        certificateService: CertificateService = StubCertificateService(),
        networkProvider: NetworkProvider? = nil,
        authenticator: any DeviceOwnerAuthenticating = FakeInstallAuthenticator([.authenticated])
    ) throws -> InstallationServiceImpl {
        let stack = try DatabaseStack(inMemory: true)
        return InstallationServiceImpl(
            ipaService: StubIPAService(),
            signingEngine: StubSigningEngine(),
            certificateService: certificateService,
            database: stack,
            taskManager: taskManager,
            networkProvider: networkProvider,
            appsDirectory: appsDir,
            stagingRoot: stagingRoot,
            authenticator: authenticator
        )
    }

    /// 构造一个真实的最小 IPA：Payload/TestApp.app/Info.plist + 一个假可执行文件，
    /// 用 stored 条目写入 ZIP（不压缩）。`extraEntries` 可追加扩展、清单、
    /// 图标等条目（路径为 IPA 内完整路径）。
    private func makeTestIPA(
        bundleID: String,
        minimumOSVersion: String? = "12.0",
        extraEntries: [(path: String, data: Data)] = []
    ) throws -> URL {
        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": "TestApp",
            "CFBundleDisplayName": "TestApp",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundleExecutable": "TestApp",
        ]
        if let minimumOSVersion {
            plist["MinimumOSVersion"] = minimumOSVersion
        }
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let ipaURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).ipa")
        var entries: [(path: String, data: Data)] = [
            ("Payload/TestApp.app/Info.plist", plistData),
            ("Payload/TestApp.app/TestApp", Data("fake-binary".utf8)),
        ]
        entries.append(contentsOf: extraEntries)
        try TestZip.write(entries: entries, to: ipaURL)
        return ipaURL
    }

    /// 构造 SC_Info/Manifest.plist 数据（SinfReplicationPaths 为给定路径列表）。
    private func makeManifestData(paths: [String]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: ["SinfReplicationPaths": paths],
            format: .xml,
            options: 0
        )
    }

    private func readPlist(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppError.validation(reason: "测试辅助：Info.plist 不是字典")
        }
        return plist
    }
}

/// 假设备主人认证器（覆盖隐藏 / 锁定应用验证门；不触真 LAContext）。
private final class FakeInstallAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [DeviceOwnerAuthResult]
    private(set) var callCount = 0

    init(_ results: [DeviceOwnerAuthResult]) {
        self.results = results
    }

    func authenticate(reason: String) async -> DeviceOwnerAuthResult {
        lock.withLock {
            callCount += 1
            return results.isEmpty ? .cancelled : results.removeFirst()
        }
    }
}

// MARK: - 最小 ZIP 读写（仅 stored 条目，供测试构造与解析真实 IPA 用）

private enum TestZip {

    static func write(entries: [(path: String, data: Data)], to url: URL) throws {
        var local = Data()
        var central = Data()
        var offset: UInt32 = 0
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = TestCRC32.checksum(entry.data)
            let size = UInt32(entry.data.count)
            local.appendLE(UInt32(0x04034b50))
            local.appendLE(UInt16(20))
            local.appendLE(UInt16(0))
            local.appendLE(UInt16(0))
            local.appendLE(UInt16(0))
            local.appendLE(UInt16(0x21))
            local.appendLE(crc)
            local.appendLE(size)
            local.appendLE(size)
            local.appendLE(UInt16(name.count))
            local.appendLE(UInt16(0))
            local.append(name)
            local.append(entry.data)
            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(size)
            central.appendLE(size)
            central.appendLE(UInt16(name.count))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt32(0))
            central.appendLE(offset)
            central.append(name)
            offset += UInt32(30 + name.count + entry.data.count)
        }
        var out = local
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(entries.count))
        out.appendLE(UInt16(entries.count))
        out.appendLE(UInt32(central.count))
        out.appendLE(centralOffset)
        out.appendLE(UInt16(0))
        try out.write(to: url)
    }

    static func readEntries(from url: URL) throws -> [String: Data] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw AppError.validation(reason: "无法读取文件：\(error.localizedDescription)")
        }
        guard data.count >= 22 else {
            throw AppError.validation(reason: "不是有效的 ZIP 文件")
        }
        var eocdOffset: Int?
        var i = data.count - 22
        while i >= max(0, data.count - 65557) {
            if data.readUInt32(at: i) == 0x06054b50 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdOffset else {
            throw AppError.validation(reason: "ZIP 文件缺少 End of Central Directory")
        }
        let count = Int(data.readUInt16(at: eocd + 10))
        let centralOffset = Int(data.readUInt32(at: eocd + 16))
        var result: [String: Data] = [:]
        var cursor = centralOffset
        for _ in 0..<count {
            guard data.readUInt32(at: cursor) == 0x02014b50 else {
                throw AppError.validation(reason: "ZIP 中央目录损坏")
            }
            let method = data.readUInt16(at: cursor + 10)
            let compressedSize = Int(data.readUInt32(at: cursor + 20))
            let nameLength = Int(data.readUInt16(at: cursor + 28))
            let extraLength = Int(data.readUInt16(at: cursor + 30))
            let commentLength = Int(data.readUInt16(at: cursor + 32))
            let localOffset = Int(data.readUInt32(at: cursor + 42))
            guard let name = String(
                data: data.subdata(in: cursor + 46 ..< cursor + 46 + nameLength),
                encoding: .utf8
            ) else {
                throw AppError.validation(reason: "ZIP 条目名不是 UTF-8")
            }
            guard method == 0 else {
                throw AppError.validation(reason: "测试 ZIP 读器仅支持 stored 条目：\(name)")
            }
            let localNameLength = Int(data.readUInt16(at: localOffset + 26))
            let localExtraLength = Int(data.readUInt16(at: localOffset + 28))
            let dataStart = localOffset + 30 + localNameLength + localExtraLength
            result[name] = data.subdata(in: dataStart ..< dataStart + compressedSize)
            cursor += 46 + nameLength + extraLength + commentLength
        }
        return result
    }
}

private enum TestCRC32 {

    static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1
            }
            table[i] = c
        }
        return table
    }()

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {

    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func readUInt16(at offset: Int) -> UInt16 {
        subdata(in: offset ..< offset + 2).withUnsafeBytes { $0.load(as: UInt16.self) }.littleEndian
    }

    func readUInt32(at offset: Int) -> UInt32 {
        subdata(in: offset ..< offset + 4).withUnsafeBytes { $0.load(as: UInt32.self) }.littleEndian
    }
}

// MARK: - 桩实现（本文件内）

/// IPA 服务桩：用最小 ZIP 读器真实解析测试 IPA 的 Info.plist，
/// 打包时真实写 ZIP；不支持导出。
private final class StubIPAService: IPAService, @unchecked Sendable {

    func parseIPA(at ipaURL: URL) async throws -> IPAMetadata {
        let entries: [String: Data]
        do {
            entries = try TestZip.readEntries(from: ipaURL)
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.validation(reason: "解析 IPA 失败：\(error.localizedDescription)")
        }
        guard let plistData = entries.first(where: {
            $0.key.hasPrefix("Payload/") && $0.key.hasSuffix(".app/Info.plist")
        })?.value else {
            throw AppError.validation(reason: "IPA 内没有 Payload/*.app/Info.plist")
        }
        return try metadata(fromPlistData: plistData)
    }

    func parseAppBundle(at appURL: URL) async throws -> IPAMetadata {
        let plistURL = appURL.appendingPathComponent("Info.plist")
        let data: Data
        do {
            data = try Data(contentsOf: plistURL)
        } catch {
            throw AppError.validation(reason: "无法读取 Info.plist：\(error.localizedDescription)")
        }
        return try metadata(fromPlistData: data)
    }

    func createIPA(from appURL: URL) async throws -> URL {
        var entries: [(path: String, data: Data)] = []
        let enumerator = FileManager.default.enumerator(at: appURL, includingPropertiesForKeys: [.isDirectoryKey])
        while let fileURL = enumerator?.nextObject() as? URL {
            let isDirectory = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory { continue }
            let relative = fileURL.path.replacingOccurrences(of: appURL.path + "/", with: "")
            let data = try Data(contentsOf: fileURL)
            entries.append(("Payload/\(appURL.lastPathComponent)/\(relative)", data))
        }
        let ipaURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-\(UUID().uuidString).ipa")
        try TestZip.write(entries: entries, to: ipaURL)
        return ipaURL
    }

    func exportSignedIPA(bundleID: String) async throws -> URL {
        throw AppError.validation(reason: "测试桩不支持导出已签名 IPA")
    }

    private func metadata(fromPlistData data: Data) throws -> IPAMetadata {
        let plist: [String: Any]
        do {
            guard let parsed = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw AppError.validation(reason: "Info.plist 不是字典")
            }
            plist = parsed
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.validation(reason: "Info.plist 解析失败：\(error.localizedDescription)")
        }
        guard let bundleID = plist["CFBundleIdentifier"] as? String else {
            throw AppError.validation(reason: "Info.plist 缺少 CFBundleIdentifier")
        }
        return IPAMetadata(
            bundleIdentifier: bundleID,
            displayName: plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String,
            version: plist["CFBundleShortVersionString"] as? String,
            buildNumber: plist["CFBundleVersion"] as? String,
            minimumOSVersion: plist["MinimumOSVersion"] as? String
        )
    }
}

/// 签名引擎桩：不做真实签名，只复制一份带 -signed 后缀的产物返回；
/// 证书校验恒返回有效（有效期 7 天）。记录每次收到的选项，
/// 供测试验证定制开关是否在委托前被清掉。
private final class StubSigningEngine: SigningEngine, @unchecked Sendable {

    var receivedOptions: [SigningOptions] = []
    /// 测试用签名耗时（纳秒）：排队测试用它把第一次安装拖慢，
    /// 让第二次调用确定落在第一次进行中。默认 0 不拖慢。
    var signDelayNanoseconds: UInt64 = 0
    /// 已开始的签名次数：排队测试用它确认第一次安装已进签名。
    private(set) var signStartedCount = 0
    /// 每次签名的起止时间：排队测试用它证明两次签名没有重叠。
    private(set) var signWindows: [(start: Date, end: Date)] = []

    func signIPA(input: URL, options: SigningOptions) async throws -> URL {
        receivedOptions.append(options)
        signStartedCount += 1
        let start = Date()
        if signDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: signDelayNanoseconds)
        }
        let signedURL = input.deletingLastPathComponent()
            .appendingPathComponent(input.deletingPathExtension().lastPathComponent + "-signed")
            .appendingPathExtension("ipa")
        try? FileManager.default.removeItem(at: signedURL)
        do {
            try FileManager.default.copyItem(at: input, to: signedURL)
        } catch {
            throw AppError.signing(reason: "测试桩复制 IPA 失败：\(error.localizedDescription)")
        }
        signWindows.append((start: start, end: Date()))
        return signedURL
    }

    func validateCertificate() async throws -> CertificateStatus {
        CertificateStatus(
            isValid: true,
            expiryDate: Date().addingTimeInterval(7 * 24 * 60 * 60),
            daysRemaining: 7
        )
    }

    func importCertificate(from fileURL: URL, password: String? = nil) async throws -> CertificateStatus {
        CertificateStatus(
            isValid: true,
            expiryDate: Date().addingTimeInterval(7 * 24 * 60 * 60),
            daysRemaining: 7
        )
    }

    func refreshApplication(bundleID: String) async throws -> RefreshResult {
        RefreshResult(bundleIdentifier: bundleID, isSuccess: true, method: .inAppManual, finishedAt: Date())
    }
}

/// 证书服务桩：以内存中的证书列表作答；生成 / 导入 / 导出 / 删除 /
/// 设为活动 / 吊销均不支持，明确抛错。
private final class StubCertificateService: CertificateService, @unchecked Sendable {

    private var certificates: [CertificateRecord]

    init(certificates: [CertificateRecord] = []) {
        self.certificates = certificates
    }

    func listCertificates() async throws -> [CertificateRecord] {
        certificates
    }

    func listSignableCertificates() async throws -> [CertificateRecord] {
        certificates.filter { !$0.isRevoked }
    }

    func certificateStatus(certificateID: String) async throws -> CertificateStatus {
        guard let record = certificates.first(where: { $0.id == certificateID }) else {
            throw AppError.validation(reason: "证书不存在：\(certificateID)")
        }
        let valid = !record.isRevoked && (record.expiryDate ?? .distantPast) > Date()
        return CertificateStatus(
            isValid: valid,
            serialNumber: record.id,
            teamIdentifier: record.teamIdentifier,
            expiryDate: record.expiryDate,
            reason: valid ? nil : "证书已过期或已吊销"
        )
    }

    func nextCertificateExpiry() async throws -> Date? {
        certificates.compactMap { $0.expiryDate }.min()
    }

    func generateCertificate() async throws -> CertificateRecord {
        throw AppError.validation(reason: "测试桩不支持生成证书")
    }

    func importCertificate(from fileURL: URL, password: String? = nil) async throws -> CertificateRecord {
        throw AppError.validation(reason: "测试桩不支持导入证书")
    }

    func exportCertificate(certificateID: String) async throws -> URL {
        throw AppError.validation(reason: "测试桩不支持导出证书")
    }

    func deleteCertificate(certificateID: String) async throws {
        throw AppError.validation(reason: "测试桩不支持删除证书")
    }

    func setActiveCertificate(certificateID: String) async throws {
        throw AppError.validation(reason: "测试桩不支持设置活动证书")
    }

    func revokeCertificate(certificateID: String) async throws {
        throw AppError.validation(reason: "测试桩不支持吊销证书")
    }
}

/// 设备网络桩：记录收到的命令；`installIpa` 记下已装 Bundle ID，
/// `isAppInstalled` 按记录作答；其它命令明确失败。
private final class StubNetworkProvider: NetworkProvider, @unchecked Sendable {

    var identifier: String = "stub"
    var executedRequests: [DeviceRequest] = []
    var installedBundleIDs: Set<String> = []
    /// 测试用装机耗时（纳秒）：排队测试用它把装机段拖慢，
    /// 让后到的安装确定在等装机槽。默认 0 不拖慢。
    var installDelayNanoseconds: UInt64 = 0
    /// 每次装机（installIpa 命令）的起止时间：排队测试用它
    /// 证明两次装机没有重叠。
    private(set) var installWindows: [(bundleID: String, start: Date, end: Date)] = []

    func connect() async throws {}

    func disconnect() async throws {}

    func healthCheck() async -> NetworkStatus {
        .connected
    }

    func execute(request: DeviceRequest) async throws -> DeviceResponse {
        executedRequests.append(request)
        switch request.command {
        case "installIpa":
            let start = Date()
            if installDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: installDelayNanoseconds)
            }
            if let bundleID = request.parameters["bundleID"] {
                installedBundleIDs.insert(bundleID)
            }
            installWindows.append((bundleID: request.parameters["bundleID"] ?? "", start: start, end: Date()))
            return DeviceResponse(isSuccess: true, payload: ["bundleID": request.parameters["bundleID"] ?? ""])
        case "isAppInstalled":
            let installed = installedBundleIDs.contains(request.parameters["bundleID"] ?? "")
            return DeviceResponse(isSuccess: true, payload: ["installed": installed ? "true" : "false"])
        default:
            return DeviceResponse(isSuccess: false, errorDescription: "未知命令：\(request.command)")
        }
    }
}
