// Phase7Wave4aTests.swift — LiveStore Phase 7 Wave 4a 测试
//
// 覆盖：设置真开关 Configuration 绑定往返与默认值（蜂窝转跳
// 总开关默认开、Dock 宽度 pt 默认 90 与非正回落、suite 分工）、
// 诊断三指上滑解锁状态机、Anisette 设置模式与登录侧判定一致性、
// 备份组装 / 编解码 / 已知键应用、描述文件 CMS 包裹解析、
// 空闲超时守卫计数配对。

import Foundation
import XCTest

@testable import LiveStore

final class Phase7Wave4aTests: XCTestCase {

    private var suiteNames: [String] = []

    override func tearDown() {
        for name in suiteNames {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    /// 独立 standard + appGroup 双 suite 的 Configuration。
    private func makeConfiguration() -> (
        configuration: Configuration, standard: UserDefaults, appGroup: UserDefaults
    ) {
        let standardName = "livestore-wave4a-std-\(UUID().uuidString)"
        let groupName = "livestore-wave4a-grp-\(UUID().uuidString)"
        suiteNames.append(contentsOf: [standardName, groupName])
        let standard = UserDefaults(suiteName: standardName)!
        let appGroup = UserDefaults(suiteName: groupName)!
        return (
            Configuration(standard: standard, appGroup: appGroup),
            standard,
            appGroup
        )
    }

    // MARK: - Configuration 默认值（与 base / 消费点一致）

    func testSettingsDefaults() {
        let (configuration, _, _) = makeConfiguration()
        // 蜂窝转跳总开关默认开（srv 决定后行为：应用内蜂窝刷新走转跳）。
        XCTAssertTrue(configuration.isCellularRefreshEnabled)
        XCTAssertFalse(configuration.diagnosticsUnlocked)
        XCTAssertTrue(configuration.disableIdleTimeoutDuringRefresh)
        XCTAssertTrue(configuration.dynamicColors)
        XCTAssertFalse(configuration.darkModeIcon)
        XCTAssertFalse(configuration.lcDontSignApp)
        XCTAssertEqual(configuration.lcDockWidth, 90)
        XCTAssertEqual(configuration.lcBreathingLightColor, "standard")
        XCTAssertEqual(
            configuration.lcMultiLaunchPriority,
            ["livestore", "livestore2", "livestore3"]
        )
        XCTAssertEqual(configuration.lcSelected32BitEmulator, "")
        // 假状态曾显示开、真实默认关的两项（自动续签 / Beta）。
        XCTAssertFalse(configuration.lcAutoRefreshEnabled)
        XCTAssertEqual(configuration.lcAutoRefreshRemainingThresholdDays, 3)
        XCTAssertFalse(configuration.isBetaUpdatesEnabled)
        XCTAssertEqual(configuration.betaUdpatesTrack, "nightly")
        XCTAssertEqual(configuration.lcJITEnablerType, 0)
        XCTAssertTrue(configuration.isBackgroundRefreshEnabled)
        XCTAssertTrue(configuration.isRenewalNotificationEnabled)
    }

    // MARK: - 绑定往返（写后新实例同 suite 读回）

    func testBoolBindingsRoundTrip() {
        let (configuration, standard, appGroup) = makeConfiguration()
        // standard suite 键
        configuration.diagnosticsUnlocked = true
        configuration.disableIdleTimeoutDuringRefresh = false
        configuration.lcLoadTweaksToSelf = true
        configuration.lcKeepSelectedWhenQuit = true
        configuration.lcWaitForDebugger = true
        configuration.lcSharePrivateDataWithLiveProcess = true
        configuration.bkNoWatchdogs = true
        configuration.lcSwitchAppWithoutAsking = true
        configuration.lcOpenWebPageWithoutAsking = true
        configuration.lcFrameShortcutIcons = true
        configuration.lcLaunchMultitaskMaximized = true
        configuration.lcHideWindowBar = true
        configuration.isCellularRefreshEnabled = false
        // appGroup suite 键
        configuration.lcDontSignApp = true
        configuration.dynamicColors = false
        configuration.darkModeIcon = true
        configuration.lcMultitaskBottomWindowBar = true
        configuration.lcAutoEndPiP = true
        configuration.lcSkipTerminatedScreen = true
        configuration.lcRestartTerminatedApp = true
        configuration.lcMaxOneAppOnStage = true
        configuration.lcRedirectURLToHost = true

        let reread = Configuration(standard: standard, appGroup: appGroup)
        XCTAssertTrue(reread.diagnosticsUnlocked)
        XCTAssertFalse(reread.disableIdleTimeoutDuringRefresh)
        XCTAssertTrue(reread.lcLoadTweaksToSelf)
        XCTAssertTrue(reread.lcKeepSelectedWhenQuit)
        XCTAssertTrue(reread.lcWaitForDebugger)
        XCTAssertTrue(reread.lcSharePrivateDataWithLiveProcess)
        XCTAssertTrue(reread.bkNoWatchdogs)
        XCTAssertTrue(reread.lcSwitchAppWithoutAsking)
        XCTAssertTrue(reread.lcOpenWebPageWithoutAsking)
        XCTAssertTrue(reread.lcFrameShortcutIcons)
        XCTAssertTrue(reread.lcLaunchMultitaskMaximized)
        XCTAssertTrue(reread.lcHideWindowBar)
        XCTAssertFalse(reread.isCellularRefreshEnabled)
        XCTAssertTrue(reread.lcDontSignApp)
        XCTAssertFalse(reread.dynamicColors)
        XCTAssertTrue(reread.darkModeIcon)
        XCTAssertTrue(reread.lcMultitaskBottomWindowBar)
        XCTAssertTrue(reread.lcAutoEndPiP)
        XCTAssertTrue(reread.lcSkipTerminatedScreen)
        XCTAssertTrue(reread.lcRestartTerminatedApp)
        XCTAssertTrue(reread.lcMaxOneAppOnStage)
        XCTAssertTrue(reread.lcRedirectURLToHost)
    }

    func testSuiteSeparation() {
        let (configuration, standard, appGroup) = makeConfiguration()
        configuration.lcDontSignApp = true
        configuration.diagnosticsUnlocked = true
        // appGroup 键只落 appGroup suite，standard 键只落 standard。
        XCTAssertNotNil(appGroup.object(forKey: Configuration.Keys.lcDontSignApp))
        XCTAssertNil(standard.object(forKey: Configuration.Keys.lcDontSignApp))
        XCTAssertNotNil(
            standard.object(forKey: Configuration.Keys.diagnosticsUnlocked)
        )
        XCTAssertNil(
            appGroup.object(forKey: Configuration.Keys.diagnosticsUnlocked)
        )
    }

    func testDockWidthRoundTripAndFallback() {
        let (configuration, _, _) = makeConfiguration()
        configuration.lcDockWidth = 120
        XCTAssertEqual(configuration.lcDockWidth, 120)
        configuration.lcDockWidth = 0
        XCTAssertEqual(configuration.lcDockWidth, 90)
        configuration.lcDockWidth = -5
        XCTAssertEqual(configuration.lcDockWidth, 90)
    }

    func testValueBindingsRoundTrip() {
        let (configuration, standard, appGroup) = makeConfiguration()
        configuration.lcBreathingLightColor = "gold"
        configuration.lcMultiLaunchPriority = ["livestore2", "livestore"]
        configuration.lcSelected32BitEmulator = "Emulator.app"
        configuration.lcJITEnablerType = 5
        configuration.betaUdpatesTrack = "stable"
        configuration.renewalNotificationMode = "failuresOnly"
        configuration.lcAutoRefreshRemainingThresholdDays = 2

        let reread = Configuration(standard: standard, appGroup: appGroup)
        XCTAssertEqual(reread.lcBreathingLightColor, "gold")
        XCTAssertEqual(reread.lcMultiLaunchPriority, ["livestore2", "livestore"])
        XCTAssertEqual(reread.lcSelected32BitEmulator, "Emulator.app")
        XCTAssertEqual(reread.lcJITEnablerType, 5)
        XCTAssertEqual(reread.betaUdpatesTrack, "stable")
        XCTAssertEqual(reread.renewalNotificationMode, "failuresOnly")
        XCTAssertEqual(reread.lcAutoRefreshRemainingThresholdDays, 2)
    }

    // MARK: - 诊断解锁状态机

    func testDiagnosticsUnlockMachine() {
        var machine = DiagnosticsUnlockMachine()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(machine.registerSwipe(at: start))
        XCTAssertFalse(machine.registerSwipe(at: start.addingTimeInterval(0.5)))
        XCTAssertTrue(machine.registerSwipe(at: start.addingTimeInterval(1)))
        // 触发后清零：再三次切回去。
        XCTAssertFalse(machine.registerSwipe(at: start.addingTimeInterval(2)))
        XCTAssertFalse(machine.registerSwipe(at: start.addingTimeInterval(2.5)))
        XCTAssertTrue(machine.registerSwipe(at: start.addingTimeInterval(3)))
    }

    func testDiagnosticsUnlockTimeoutResetsCount() {
        var machine = DiagnosticsUnlockMachine()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(machine.registerSwipe(at: start))
        XCTAssertFalse(machine.registerSwipe(at: start.addingTimeInterval(0.5)))
        // 间隔超 2 秒：重新计数，本次是第一次。
        XCTAssertFalse(machine.registerSwipe(at: start.addingTimeInterval(5)))
        XCTAssertEqual(machine.count, 1)
        XCTAssertFalse(machine.registerSwipe(at: start.addingTimeInterval(5.5)))
        XCTAssertTrue(machine.registerSwipe(at: start.addingTimeInterval(6)))
    }

    // MARK: - Anisette 模式一致性（设置页 vs 登录侧）

    func testAnisetteModeConsistency() throws {
        let (configuration, _, _) = makeConfiguration()

        // 默认：本机 ODA 开 → onDevice / remoteODA。
        XCTAssertEqual(
            AnisetteEffectiveMode.resolve(configuration: configuration),
            .onDevice
        )
        var loginMode = try AccountSessionService.resolveAnisetteMode(
            configuration: configuration
        )
        guard case .remoteODA = loginMode else {
            return XCTFail("默认应为 remoteODA，实际 \(loginMode)")
        }

        // 自定义 URL → custom / remote(同 URL)。
        configuration.customAnisetteURL = "https://ani.example.com"
        XCTAssertEqual(
            AnisetteEffectiveMode.resolve(configuration: configuration),
            .custom(URL(string: "https://ani.example.com")!)
        )
        loginMode = try AccountSessionService.resolveAnisetteMode(
            configuration: configuration
        )
        guard case .remote(let server) = loginMode else {
            return XCTFail("自定义应为 remote，实际 \(loginMode)")
        }
        XCTAssertEqual(server.absoluteString, "https://ani.example.com")

        // 离线优先于自定义 → offline / localODA。
        configuration.isAnisetteOfflineMode = true
        XCTAssertEqual(
            AnisetteEffectiveMode.resolve(configuration: configuration),
            .offline
        )
        loginMode = try AccountSessionService.resolveAnisetteMode(
            configuration: configuration
        )
        guard case .localODA = loginMode else {
            return XCTFail("离线应为 localODA，实际 \(loginMode)")
        }

        // 关离线、清自定义、关本机 → defaultRemote / remote(默认地址)。
        configuration.isAnisetteOfflineMode = false
        configuration.customAnisetteURL = nil
        configuration.useOnDeviceAnisette = false
        XCTAssertEqual(
            AnisetteEffectiveMode.resolve(configuration: configuration),
            .defaultRemote
        )
        loginMode = try AccountSessionService.resolveAnisetteMode(
            configuration: configuration
        )
        guard case .remote = loginMode else {
            return XCTFail("默认远程应为 remote，实际 \(loginMode)")
        }
    }

    // MARK: - 备份组装 / 编解码 / 已知键应用

    @MainActor
    func testBackupRoundTripAndApply() async throws {
        let (configuration, _, _) = makeConfiguration()
        configuration.isCellularRefreshEnabled = false
        configuration.lcJITEnablerType = 2
        configuration.lcDockWidth = 111
        configuration.betaUdpatesTrack = "stable"

        let viewModel = SettingsDetailViewModel(
            configuration: configuration,
            pairingFileStore: PairingFileStore(configuration: configuration),
            loopbackProvider: MinimuxerLoopbackProvider(
                configuration: configuration
            )
        )
        let backup = viewModel.makeBackup()
        XCTAssertEqual(backup.values["isCellularRefreshEnabled"], .bool(false))
        XCTAssertEqual(backup.values["lcJITEnablerType"], .int(2))
        XCTAssertEqual(backup.values["lcDockWidth"], .double(111))
        XCTAssertEqual(backup.values["betaUdpatesTrack"], .string("stable"))

        // 编解码往返（与导出 / 导入同策略）。
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SettingsBackup.self, from: data)
        XCTAssertEqual(decoded.values, backup.values)
        XCTAssertEqual(decoded.version, 1)

        // 改回默认后导入文件，已知键被应用、未知键被忽略。
        configuration.isCellularRefreshEnabled = true
        configuration.lcJITEnablerType = 0
        var tampered = decoded
        tampered.values["unknownKey"] = .bool(true)
        tampered.pairingFileContent = nil
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wave4a-backup-\(UUID().uuidString).json")
        try encoder.encode(tampered).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        await viewModel.importBackup(from: fileURL)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(configuration.isCellularRefreshEnabled)
        XCTAssertEqual(configuration.lcJITEnablerType, 2)
        XCTAssertEqual(configuration.lcDockWidth, 111)
        XCTAssertEqual(configuration.betaUdpatesTrack, "stable")
    }

    // MARK: - 描述文件解析

    func testProvisioningProfileParse() throws {
        let expiry = Date(timeIntervalSince1970: 1_900_000_000)
        let plist: [String: Any] = [
            "UUID": "12345678-1234-1234-1234-1234567890AB",
            "Name": "LiveStore Test",
            "ExpirationDate": expiry,
            "Entitlements": [
                "application-identifier": "TEAMID.com.example.app",
            ],
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0
        )
        // CMS 包裹：plist 前后加二进制噪声。
        var wrapped = Data([0x30, 0x82, 0x0A, 0x00])
        wrapped.append(plistData)
        wrapped.append(Data([0x00, 0xFF, 0x10]))

        let info = ProvisioningProfileInfo.parse(data: wrapped)
        XCTAssertEqual(info?.uuid, "12345678-1234-1234-1234-1234567890AB")
        XCTAssertEqual(info?.name, "LiveStore Test")
        XCTAssertEqual(info?.applicationIdentifier, "TEAMID.com.example.app")
        XCTAssertEqual(info?.expirationDate, expiry)
        XCTAssertEqual(info?.isExpired, false)

        // 无 plist 段 / 缺 UUID → nil，不伪造条目。
        XCTAssertNil(ProvisioningProfileInfo.parse(data: Data([0x00, 0x01])))
        let noUUID = try PropertyListSerialization.data(
            fromPropertyList: ["Name": "x"], format: .xml, options: 0
        )
        XCTAssertNil(ProvisioningProfileInfo.parse(data: noUUID))
    }

    // MARK: - 空闲超时守卫计数

    @MainActor
    func testIdleTimeoutGuardPairing() {
        let (configuration, _, _) = makeConfiguration()
        let guardObject = IdleTimeoutGuard()

        // 开关关：begin 无操作，end 配对无副作用。
        configuration.disableIdleTimeoutDuringRefresh = false
        XCTAssertFalse(guardObject.begin(configuration: configuration))
        guardObject.end(began: false)

        // 开关开：嵌套计数，全部结束才恢复。
        configuration.disableIdleTimeoutDuringRefresh = true
        XCTAssertTrue(guardObject.begin(configuration: configuration))
        XCTAssertTrue(guardObject.begin(configuration: configuration))
        guardObject.end(began: true)
        guardObject.end(began: true)
        // 多余 end 不崩、不负计数。
        guardObject.end(began: true)
        XCTAssertTrue(guardObject.begin(configuration: configuration))
        guardObject.end(began: true)
    }
}
