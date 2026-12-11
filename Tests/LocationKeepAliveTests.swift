// LocationKeepAliveTests.swift — LiveStore 位置保活（后台服务模式分流）
//
// 位置保活器决策矩阵 / 模式解析 / 模式开关分流的单元测试。
// 定位管理器用假实现，不启动真定位、不请求真授权。
// 与 RuntimeTests 同款夹具：全部落盘都在临时目录，
// 真实 Documents / App Group 从不被碰。

import CoreLocation
import Foundation
import XCTest
@testable import LiveStore

/// `CLLocationManager` 假实现：不启动真定位，只记调用。
final class FakeLocationManager: LocationManaging {
    var delegate: (any CLLocationManagerDelegate)?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    var allowsBackgroundLocationUpdates = false
    var desiredAccuracy: CLLocationAccuracy = kCLLocationAccuracyBest
    var pausesLocationUpdatesAutomatically = true
    var startCount = 0
    var stopCount = 0
    var requestAlwaysCount = 0

    func requestAlwaysAuthorization() { requestAlwaysCount += 1 }
    func startUpdatingLocation() { startCount += 1 }
    func stopUpdatingLocation() { stopCount += 1 }
}

/// 保活器间谍：只记 `KeepAliveService` 调用。
final class FakeKeeper: KeepAliveService {
    var refreshCount = 0
    var suspendCount = 0
    var resumeCount = 0

    func refresh() { refreshCount += 1 }
    func suspendForSelfInstall() { suspendCount += 1 }
    func resumeAfterSelfInstall() { resumeCount += 1 }
}

final class LocationKeepAliveTests: XCTestCase {

    private var tempRoot: URL!
    private var paths: RuntimePaths!
    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveStoreLocationTests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        paths = RuntimePaths(
            docRoot: tempRoot.appendingPathComponent("Documents", isDirectory: true),
            groupRoot: tempRoot.appendingPathComponent("Group", isDirectory: true)
        )
        try! FileManager.default.createDirectory(at: paths.docRoot, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: paths.groupRoot!, withIntermediateDirectories: true)
        testDefaults = UserDefaults(suiteName: "LiveStoreLocationTests")!
        testDefaults.removePersistentDomain(forName: "LiveStoreLocationTests")
        MultitaskManager.resetForTests()
    }

    override func tearDown() {
        MultitaskManager.resetForTests()
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        testDefaults?.removePersistentDomain(forName: "LiveStoreLocationTests")
        tempRoot = nil
        paths = nil
        testDefaults = nil
        super.tearDown()
    }

    // MARK: - Fixtures

    private func makeConfiguration(mode: String? = nil) -> Configuration {
        let configuration = Configuration(standard: testDefaults, appGroup: testDefaults)
        if let mode {
            configuration.backgroundServiceMode = mode
        }
        return configuration
    }

    private func makeKeeper(
        configuration: Configuration,
        fake: FakeLocationManager
    ) -> LocationKeepAlive {
        LocationKeepAlive(configuration: configuration, paths: paths, manager: fake)
    }

    /// 除授权态外全部有利：位置模式 + 总开关开 + 已切后台 + 有游客在跑。
    private func makeFavorable(
        status: CLAuthorizationStatus = .authorizedAlways
    ) -> (LocationKeepAlive, FakeLocationManager, Configuration) {
        let configuration = makeConfiguration(mode: "location")
        configuration.lcKeepAliveEnabled = true
        configuration.isBackgroundServiceEnabled = true
        let fake = FakeLocationManager()
        fake.authorizationStatus = status
        let keeper = makeKeeper(configuration: configuration, fake: fake)
        keeper.backgroundedOverrideForTests = true
        MultitaskManager.registerMultitaskContainer(container: "com.example.guest")
        return (keeper, fake, configuration)
    }

    private func makeSwitch(
        configuration: Configuration,
        audio: FakeKeeper,
        fake: FakeLocationManager
    ) -> (KeepAliveModeSwitch, LocationKeepAlive) {
        let location = makeKeeper(configuration: configuration, fake: fake)
        let modeSwitch = KeepAliveModeSwitch(configuration: configuration, audio: audio, location: location)
        return (modeSwitch, location)
    }

    // MARK: - 决策矩阵与模式解析

    func testLocationDecisionMatrix() {
        XCTAssertTrue(LocationKeepAlive.shouldKeepAlive(
            enabled: true, guestsRunning: true, isBackgrounded: true,
            limitReached: false, authorized: true))
        XCTAssertFalse(LocationKeepAlive.shouldKeepAlive(
            enabled: false, guestsRunning: true, isBackgrounded: true,
            limitReached: false, authorized: true))
        XCTAssertFalse(LocationKeepAlive.shouldKeepAlive(
            enabled: true, guestsRunning: false, isBackgrounded: true,
            limitReached: false, authorized: true))
        XCTAssertFalse(LocationKeepAlive.shouldKeepAlive(
            enabled: true, guestsRunning: true, isBackgrounded: false,
            limitReached: false, authorized: true))
        XCTAssertFalse(LocationKeepAlive.shouldKeepAlive(
            enabled: true, guestsRunning: true, isBackgrounded: true,
            limitReached: true, authorized: true))
        // 音频矩阵没有的一项：无 Always 授权即不定位。
        XCTAssertFalse(LocationKeepAlive.shouldKeepAlive(
            enabled: true, guestsRunning: true, isBackgrounded: true,
            limitReached: false, authorized: false))
    }

    func testBackgroundServiceModeParsingFallsBackToAudio() {
        XCTAssertEqual(BackgroundServiceMode(rawMode: "audio"), .audio)
        XCTAssertEqual(BackgroundServiceMode(rawMode: "location"), .location)
        XCTAssertEqual(BackgroundServiceMode(rawMode: ""), .audio)
        XCTAssertEqual(BackgroundServiceMode(rawMode: "bogus"), .audio)
        XCTAssertEqual(BackgroundServiceMode(rawMode: "LOCATION"), .audio)
    }

    func testLimitSecondsMirrorsAudioKeeper() {
        let configuration = makeConfiguration()
        let keeper = makeKeeper(configuration: configuration, fake: FakeLocationManager())
        XCTAssertEqual(keeper.limitSeconds, 0)
        configuration.lcKeepAliveLimitMinutes = 5
        XCTAssertEqual(keeper.limitSeconds, 300)
    }

    // MARK: - 安装：只配管理器，不弹授权、不起更新

    func testInstallConfiguresReducedAccuracyWithoutPrompting() {
        let configuration = makeConfiguration(mode: "location")
        let fake = FakeLocationManager()
        let keeper = makeKeeper(configuration: configuration, fake: fake)
        keeper.install()
        XCTAssertTrue(fake.allowsBackgroundLocationUpdates)
        XCTAssertEqual(fake.desiredAccuracy, kCLLocationAccuracyReduced)
        XCTAssertFalse(fake.pausesLocationUpdatesAutomatically)
        XCTAssertNotNil(fake.delegate)
        XCTAssertEqual(fake.requestAlwaysCount, 0)
        XCTAssertEqual(fake.startCount, 0)
        // 重复安装无操作。
        keeper.install()
        XCTAssertEqual(fake.requestAlwaysCount, 0)
        XCTAssertEqual(fake.startCount, 0)
    }

    // MARK: - refresh 起 / 停路径

    func testRefreshStartsWhenAllConditionsMet() {
        let (keeper, fake, _) = makeFavorable()
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 1)
        XCTAssertTrue(keeper.isUpdating)
        // 已在定位时重复 refresh 不重复起更新。
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 1)
    }

    func testRefreshStopsWhenModeIsAudio() {
        let (keeper, fake, configuration) = makeFavorable()
        // 先在位置模式起定位，再切回音频模式。
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 1)
        configuration.backgroundServiceMode = "audio"
        keeper.refresh()
        XCTAssertEqual(fake.stopCount, 1)
        XCTAssertFalse(keeper.isUpdating)
    }

    func testRefreshStopsWithoutAlwaysAuthorization() {
        for status in [CLAuthorizationStatus.notDetermined, .restricted, .denied, .authorizedWhenInUse] {
            let (keeper, fake, _) = makeFavorable(status: status)
            keeper.refresh()
            XCTAssertEqual(fake.startCount, 0, "status \(status.rawValue) 不应起定位")
            XCTAssertFalse(keeper.isUpdating)
            MultitaskManager.resetForTests()
        }
    }

    func testRefreshStopsWhenServiceDisabled() {
        let (keeper, fake, configuration) = makeFavorable()
        configuration.isBackgroundServiceEnabled = false
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 0)
        configuration.isBackgroundServiceEnabled = true
        configuration.lcKeepAliveEnabled = false
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 0)
    }

    func testRefreshStopsWhenForegroundedOrNoGuests() {
        let (keeper, fake, _) = makeFavorable()
        keeper.backgroundedOverrideForTests = false
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 0)
        keeper.backgroundedOverrideForTests = true
        MultitaskManager.resetForTests()
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 0)
    }

    // 保活上限闩锁的时序（起播后满上限才置位）与音频保活同款，
    // 无时钟接缝无法在单元测试里驱动；决策函数侧已覆盖。

    // MARK: - 授权入口与回调

    func testRequestAlwaysAuthorizationForwardsToManager() {
        let configuration = makeConfiguration(mode: "location")
        let fake = FakeLocationManager()
        fake.authorizationStatus = .authorizedAlways
        let keeper = makeKeeper(configuration: configuration, fake: fake)
        XCTAssertEqual(keeper.authorizationStatus, .authorizedAlways)
        keeper.requestAlwaysAuthorization()
        XCTAssertEqual(fake.requestAlwaysCount, 1)
    }

    func testAuthorizationChangeTriggersRefresh() {
        let (keeper, fake, _) = makeFavorable()
        keeper.locationManagerDidChangeAuthorization(CLLocationManager())
        XCTAssertEqual(fake.startCount, 1)
        XCTAssertTrue(keeper.isUpdating)
    }

    // MARK: - 自装挂起 / 恢复

    func testSuspendResumeForSelfInstall() {
        let (keeper, fake, _) = makeFavorable()
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 1)
        keeper.suspendForSelfInstall()
        XCTAssertEqual(fake.stopCount, 1)
        XCTAssertFalse(keeper.isUpdating)
        // 挂起期间 refresh 不重起。
        keeper.refresh()
        XCTAssertEqual(fake.startCount, 1)
        // 重复挂起无操作。
        keeper.suspendForSelfInstall()
        XCTAssertEqual(fake.stopCount, 1)
        keeper.resumeAfterSelfInstall()
        XCTAssertEqual(fake.startCount, 2)
        XCTAssertTrue(keeper.isUpdating)
        // 未挂起时恢复无操作。
        keeper.resumeAfterSelfInstall()
        XCTAssertEqual(fake.startCount, 2)
    }

    // MARK: - 模式开关分流

    func testSwitchAudioModeRefreshesAudioStopsLocation() {
        let configuration = makeConfiguration(mode: "audio")
        let audio = FakeKeeper()
        let fake = FakeLocationManager()
        let (modeSwitch, location) = makeSwitch(configuration: configuration, audio: audio, fake: fake)
        modeSwitch.refresh()
        XCTAssertEqual(audio.refreshCount, 1)
        XCTAssertEqual(audio.suspendCount, 0)
        XCTAssertEqual(fake.startCount, 0)
        // stop() 是幂等的（2ce4651）：从未起过更新的 keeper 不调
        // 系统停接口；位置停的实际保证是 isUpdating 为 false。
        XCTAssertEqual(fake.stopCount, 0)
        XCTAssertFalse(location.isUpdating)
    }

    func testSwitchLocationModeSuspendsAudioStartsLocation() {
        let configuration = makeConfiguration(mode: "location")
        configuration.lcKeepAliveEnabled = true
        configuration.isBackgroundServiceEnabled = true
        let audio = FakeKeeper()
        let fake = FakeLocationManager()
        fake.authorizationStatus = .authorizedAlways
        let (modeSwitch, location) = makeSwitch(configuration: configuration, audio: audio, fake: fake)
        location.backgroundedOverrideForTests = true
        MultitaskManager.registerMultitaskContainer(container: "com.example.guest")
        modeSwitch.refresh()
        XCTAssertEqual(audio.suspendCount, 1)
        XCTAssertEqual(audio.refreshCount, 0)
        XCTAssertEqual(fake.startCount, 1)
        XCTAssertTrue(location.isUpdating)
        // 第二次 refresh 不重复闩锁音频、不重复起定位。
        modeSwitch.refresh()
        XCTAssertEqual(audio.suspendCount, 1)
        XCTAssertEqual(fake.startCount, 1)
    }

    func testSwitchToggleOffStopsBoth() {
        // 位置模式下关总开关：位置停，音频保持闩锁（不新调）。
        let configuration = makeConfiguration(mode: "location")
        configuration.lcKeepAliveEnabled = true
        configuration.isBackgroundServiceEnabled = true
        let audio = FakeKeeper()
        let fake = FakeLocationManager()
        fake.authorizationStatus = .authorizedAlways
        let (modeSwitch, location) = makeSwitch(configuration: configuration, audio: audio, fake: fake)
        location.backgroundedOverrideForTests = true
        MultitaskManager.registerMultitaskContainer(container: "com.example.guest")
        modeSwitch.refresh()
        XCTAssertEqual(fake.startCount, 1)
        configuration.isBackgroundServiceEnabled = false
        modeSwitch.refresh()
        XCTAssertEqual(fake.stopCount, 1)
        XCTAssertFalse(location.isUpdating)
        XCTAssertEqual(audio.suspendCount, 1)
        XCTAssertEqual(audio.refreshCount, 0)
        // 音频模式下关总开关：音频被 refresh（内部停播），位置停。
        configuration.backgroundServiceMode = "audio"
        audio.refreshCount = 0
        modeSwitch.refresh()
        XCTAssertEqual(audio.refreshCount, 1)
        // 这次音频模式 refresh 的位置 stop 是对已停 keeper 的
        // 重复调用，幂等不计；只计关总开关那次真停。
        XCTAssertEqual(fake.stopCount, 1)
    }

    func testSwitchModeChangeMidRunSwapsKeepers() {
        let configuration = makeConfiguration(mode: "audio")
        configuration.lcKeepAliveEnabled = true
        configuration.isBackgroundServiceEnabled = true
        let audio = FakeKeeper()
        let fake = FakeLocationManager()
        fake.authorizationStatus = .authorizedAlways
        let (modeSwitch, location) = makeSwitch(configuration: configuration, audio: audio, fake: fake)
        location.backgroundedOverrideForTests = true
        MultitaskManager.registerMultitaskContainer(container: "com.example.guest")
        // 音频模式：音频刷新，位置停。
        modeSwitch.refresh()
        XCTAssertEqual(audio.refreshCount, 1)
        XCTAssertEqual(fake.startCount, 0)
        // 切位置：音频闩锁，位置起。
        configuration.backgroundServiceMode = "location"
        modeSwitch.refresh()
        XCTAssertEqual(audio.suspendCount, 1)
        XCTAssertEqual(fake.startCount, 1)
        XCTAssertTrue(location.isUpdating)
        // 切回音频：音频恢复并刷新，位置停。
        configuration.backgroundServiceMode = "audio"
        modeSwitch.refresh()
        XCTAssertEqual(audio.resumeCount, 1)
        XCTAssertEqual(audio.refreshCount, 2)
        // 第一次音频模式 refresh 的 stop 是对未起更新 keeper 的
        // 空操作，不计；只计这次切回的真停。
        XCTAssertEqual(fake.stopCount, 1)
        XCTAssertFalse(location.isUpdating)
    }

    func testSwitchSelfInstallAcrossModeChange() {
        let configuration = makeConfiguration(mode: "location")
        configuration.lcKeepAliveEnabled = true
        configuration.isBackgroundServiceEnabled = true
        let audio = FakeKeeper()
        let fake = FakeLocationManager()
        fake.authorizationStatus = .authorizedAlways
        let (modeSwitch, location) = makeSwitch(configuration: configuration, audio: audio, fake: fake)
        location.backgroundedOverrideForTests = true
        MultitaskManager.registerMultitaskContainer(container: "com.example.guest")
        modeSwitch.refresh()
        XCTAssertEqual(audio.suspendCount, 1)
        XCTAssertEqual(fake.startCount, 1)
        // 位置模式下自装武装：位置停；音频本就闩锁，不重复调。
        modeSwitch.suspendForSelfInstall()
        XCTAssertEqual(audio.suspendCount, 1)
        XCTAssertEqual(fake.stopCount, 1)
        XCTAssertFalse(location.isUpdating)
        // 自装恢复：位置重起；音频仍被模式层闩锁，绝不恢复。
        modeSwitch.resumeAfterSelfInstall()
        XCTAssertEqual(audio.resumeCount, 0)
        XCTAssertEqual(fake.startCount, 2)
        XCTAssertTrue(location.isUpdating)
        // 此时切回音频：模式层松开，音频才恢复。
        configuration.backgroundServiceMode = "audio"
        modeSwitch.refresh()
        XCTAssertEqual(audio.resumeCount, 1)
        XCTAssertEqual(audio.refreshCount, 1)
        XCTAssertFalse(location.isUpdating)
    }

    func testSwitchSelfInstallWhileAudioMode() {
        let configuration = makeConfiguration(mode: "audio")
        let audio = FakeKeeper()
        let fake = FakeLocationManager()
        let (modeSwitch, location) = makeSwitch(configuration: configuration, audio: audio, fake: fake)
        modeSwitch.suspendForSelfInstall()
        XCTAssertEqual(audio.suspendCount, 1)
        // 音频模式下位置 keeper 从未起过更新，stop() 幂等
        // 不调系统接口；音频闩锁才是这次武装的实际效果。
        XCTAssertEqual(fake.stopCount, 0)
        XCTAssertFalse(location.isUpdating)
        // 重复武装无操作。
        modeSwitch.suspendForSelfInstall()
        XCTAssertEqual(audio.suspendCount, 1)
        modeSwitch.resumeAfterSelfInstall()
        XCTAssertEqual(audio.resumeCount, 1)
        // 未武装时恢复无操作。
        modeSwitch.resumeAfterSelfInstall()
        XCTAssertEqual(audio.resumeCount, 1)
    }
}
