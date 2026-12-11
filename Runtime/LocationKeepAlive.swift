// LocationKeepAlive.swift — LiveStore 位置保活（后台服务模式分流）。
//
// 与 `CZFHostKeepAlive`（静默音频保活）互斥的第二种后台服务：
// CoreLocation 持续定位 + `location` 后台模式，让宿主进程在后台
// 不被系统回收。只在 `backgroundServiceMode == "location"` 时工作；
// 模式为 `audio`（默认）或其它未知值时一律走音频保活，音频路径
// 行为不变（`KeepAliveModeSwitch.refresh()` 在音频模式下只是
// 前面多一次位置 `stop()`——从未起过更新时是空操作）。
//
// 隐私：定位坐标从不读取、不记录、不上传。`didUpdateLocations`
// 故意不实现——保活只需要“持续定位”这一后台模式断言本身，
// 不需要知道人在哪。精度恒为 reduced（`kCLLocationAccuracyReduced`，
// 与 Info.plist 的 `NSLocationDefaultAccuracyReduced` 一致），
// 绝不用 best 精度；`pausesLocationUpdatesAutomatically = false`
// 保证后台不被系统暂停。
//
// 激活条件与音频保活同款（见 `shouldKeepAlive`）：总开关开 +
// 有游客在跑 + 宿主已切后台 + 本轮未到上限 + 已获 Always 授权。
// 后台定位必须 Always 授权才有效；WhenInUse 下切后台即停，
// 故 `authorized` 只认 `.authorizedAlways`。
//
// 模式分流的唯一入口是 `KeepAliveModeSwitch`（见本文件末尾）：
// 所有外部刷新触发点（运行中应用变化、前后台切换、设置翻转、
// 自装挂起/恢复）都经它；它同时是音频保活 `suspendForSelfInstall`
// 闩锁的唯一持有者——模式与自装两层挂起原因在它内部合成，
// 任一层持有时音频保活都保持闩锁，杜绝模式切换与自装恢复
// 互相误清闩锁（例如位置模式下一次自装恢复把音频重新点起来）。
//
// 测试：定位管理器经 `LocationManaging` 协议注入（假实现不
// 启动真定位）；决策是纯函数 `shouldKeepAlive(...)`；
// `backgroundedOverrideForTests` 覆盖前后台判定。
import CoreLocation
import Foundation
import UIKit

/// `CLLocationManager` 的最小抽象：测试注入假实现，不启动真定位。
public protocol LocationManaging: AnyObject {
    var delegate: (any CLLocationManagerDelegate)? { get set }
    var authorizationStatus: CLAuthorizationStatus { get }
    var allowsBackgroundLocationUpdates: Bool { get set }
    var desiredAccuracy: CLLocationAccuracy { get set }
    var pausesLocationUpdatesAutomatically: Bool { get set }
    func requestAlwaysAuthorization()
    func startUpdatingLocation()
    func stopUpdatingLocation()
}

extension CLLocationManager: LocationManaging {}

/// 保活器公共面：模式开关只经这三个方法驱动任一保活器，
/// 不碰各自的启动细节。
public protocol KeepAliveService: AnyObject {
    func refresh()
    func suspendForSelfInstall()
    func resumeAfterSelfInstall()
}

extension CZFHostKeepAlive: KeepAliveService {}

extension LocationKeepAlive: KeepAliveService {}

/// 后台服务模式（`Configuration.backgroundServiceMode` 的解析结果）。
/// 未知值一律回落 `audio`：旧版本 / 手写坏值不断音频保活。
public enum BackgroundServiceMode: String, Sendable {
    case audio
    case location

    public init(rawMode: String) {
        self = rawMode == "location" ? .location : .audio
    }
}

/// 宿主侧位置保活：宿主切后台时若有游客在跑，让宿主自己持续
/// 定位，宿主进程保持运行，游客所在的 LiveProcess Extension
/// 才不被系统回收。与音频保活互斥，同一时间只跑一种。
public final class LocationKeepAlive: NSObject, @unchecked Sendable, CLLocationManagerDelegate {

    public static let shared = LocationKeepAlive(configuration: Configuration(), paths: RuntimePaths())

    private let configuration: Configuration
    private let paths: RuntimePaths
    private let manager: any LocationManaging
    private let log: CZFKeepAliveLog

    private var installed = false
    private var isBackgrounded = false
    /// 当前是否在持续定位（设置页 / 诊断读它，不读定位数据）。
    public private(set) var isUpdating = false
    private var keepAliveStartedAt: Date?
    /// 保活上限闩锁：本轮后台定位满上限后置位，refresh 不再重起；
    /// 回前台时清零，下一轮后台重新计时（与音频保活同款）。
    private var limitReached = false
    /// 自装挂起闩锁（P8-036 同款）：自装武装期间置位，refresh
    /// 不再起定位；安装结束 / 失败后由 resumeAfterSelfInstall 清除。
    private var selfInstallSuspended = false
    /// 上限定时器：与音频保活同款的一次性定时，到上限整点触发停定位。
    private var limitTimer: Timer?
    // block 观察者返的 token 必须留住——NotificationCenter 不强持有
    // 它，丢掉就当场注销。
    private var observerTokens: [NSObjectProtocol] = []

    /// 测试钩子：设置后 `refresh()` 用它代替真实前后台状态
    ///（通知投递是异步的，测试里不靠它驱动）。
    var backgroundedOverrideForTests: Bool?

    /// 保活日志目录：与音频保活同一份 `<appGroup>/CZFKeepAlive/`。
    public var logDirectory: URL {
        paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true)
    }

    public init(
        configuration: Configuration,
        paths: RuntimePaths,
        manager: any LocationManaging = CLLocationManager(),
        log: CZFKeepAliveLog? = nil
    ) {
        self.configuration = configuration
        self.paths = paths
        self.manager = manager
        self.log = log ?? CZFKeepAliveLog(
            directory: paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true),
            configuration: configuration
        )
        super.init()
    }

    // MARK: - 纯决策（可测试，不碰定位）

    /// 定位起/停决策：开关开 + 有游客在跑 + 宿主已切后台 +
    /// 本轮未到上限 + 已获 Always 授权。与音频 `shouldPlay`
    /// 同矩阵，只多 `authorized` 一项（后台定位无 Always
    /// 授权即无效，起更新也是空转）。
    public static func shouldKeepAlive(
        enabled: Bool,
        guestsRunning: Bool,
        isBackgrounded: Bool,
        limitReached: Bool,
        authorized: Bool
    ) -> Bool {
        enabled && guestsRunning && isBackgrounded && !limitReached && authorized
    }

    /// 保活上限（秒）：0 = 不限。设置键存分钟（与音频保活共用）。
    public var limitSeconds: TimeInterval {
        let minutes = configuration.lcKeepAliveLimitMinutes
        return minutes > 0 ? TimeInterval(minutes * 60) : 0
    }

    /// 当前授权态（设置页读它决定显不显示“始终允许”入口）。
    public var authorizationStatus: CLAuthorizationStatus {
        manager.authorizationStatus
    }

    /// 请求 Always 授权：只由设置页用户点按调用；iOS 只在
    /// 未决定时弹框，已决定时静默无操作；本身不起更新，
    /// 授权结果经 delegate 回调触发 `refresh()`。
    public func requestAlwaysAuthorization() {
        manager.requestAlwaysAuthorization()
    }

    // MARK: - 安装与刷新

    /// App 启动时调一次（经 `KeepAliveModeSwitch.install()`）：
    /// 配定位管理器 + 装前后台观察者（主队列）。不请求授权、
    /// 不起更新——授权只由设置页显式触发。
    public func install() {
        guard !installed else { return }
        installed = true
        manager.delegate = self
        manager.allowsBackgroundLocationUpdates = true
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        manager.pausesLocationUpdatesAutomatically = false
        isBackgrounded = UIApplication.shared.applicationState == .background
        log.trimIfNeeded()
        log.event("位置", "keep-alive-install", [
            "state": "\(UIApplication.shared.applicationState.rawValue)",
            "enabled": "\(configuration.lcKeepAliveEnabled)",
            "mode": configuration.backgroundServiceMode,
            "status": "\(manager.authorizationStatus.rawValue)",
            "pid": "\(ProcessInfo.processInfo.processIdentifier)"])
        let center = NotificationCenter.default
        observerTokens.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isBackgrounded = true
            self?.refresh()
        })
        observerTokens.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isBackgrounded = false
            self?.limitReached = false
            self?.refresh()
        })
        // 提前启动：上滑切 App 时 WillResignActive 先于 DidEnterBackground，
        // 这里就先定位，切后台时定位会话已经是激活态。
        observerTokens.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isBackgrounded = true
            self?.refresh()
        })
        observerTokens.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isBackgrounded = false
            self?.limitReached = false
            self?.refresh()
        })
    }

    /// 开关/游客数/前后台/授权任一变化时调：重算该不该定位（主队列）。
    /// 模式不是 `location` 时直接停——别的触发点误调也不起更新。
    /// 游客判定只读 MultitaskManager 的容器注册表与系统场景数——
    /// 绝不能在这里碰 UI 耦合的多任务管理器（与音频保活同款）。
    public func refresh() {
        // 模式自闸：音频模式下位置保活绝不起更新。
        guard BackgroundServiceMode(rawMode: configuration.backgroundServiceMode) == .location else {
            stop(reason: "mode-audio")
            return
        }
        // Wave 4a：用户自定义「后台服务」总开关与保活开关叠加，
        // 任一关即不定位（与音频保活同款）。
        let enabled = configuration.lcKeepAliveEnabled
            && configuration.isBackgroundServiceEnabled
        // 虚拟模式：注册表里有容器即有游客。原生模式：游客是独立
        // 场景，主场景之外多一个即有游客。
        let multitasking = MultitaskManager.isMultitasking()
        let sceneCount = UIApplication.shared.connectedScenes.count
        let guestsRunning = multitasking || sceneCount > 1
        let backgrounded = backgroundedOverrideForTests ?? isBackgrounded
        // 保活上限：本轮已定位满就闩锁，refresh 不再重起（整点停定位由
        // 上限定时器负责，这里是事件驱动路径的同一道闸）。
        if !limitReached, limitSeconds > 0, let started = keepAliveStartedAt,
           Date().timeIntervalSince(started) >= limitSeconds {
            limitReached = true
        }
        let authorized = manager.authorizationStatus == .authorizedAlways
        // 自装挂起闩锁叠加：武装期间绝不起定位（P8-036 同款）。
        let decision = Self.shouldKeepAlive(
            enabled: enabled,
            guestsRunning: guestsRunning,
            isBackgrounded: backgrounded,
            limitReached: limitReached,
            authorized: authorized
        ) && !selfInstallSuspended
        log.event("位置", "keep-alive-refresh", [
            "enabled": "\(enabled)",
            "guests": "\(guestsRunning)",
            "multitask": "\(multitasking)",
            "scenes": "\(sceneCount)",
            "bg": "\(backgrounded)",
            "updating": "\(isUpdating)",
            "authorized": "\(authorized)",
            "limitReached": "\(limitReached)",
            "decision": decision ? "start" : "stop"])
        if decision {
            start()
        } else {
            stop()
        }
        syncLimitTimer()
    }

    /// 自装挂起前停保活（P8-036 同款，主队列调用）：置闩锁并
    /// 立即停定位，让进程能被 suspend 挂起到桌面、被系统正常替换。
    /// 重复调用无操作。
    public func suspendForSelfInstall() {
        guard !selfInstallSuspended else { return }
        selfInstallSuspended = true
        log.event("位置", "keep-alive-self-install-suspend", [
            "updating": "\(isUpdating)"])
        stop(reason: "selfInstall")
    }

    /// 自装结束 / 失败后恢复保活（P8-036 同款，主队列调用）：
    /// 清闩锁并按当前前后台 / 游客状态 refresh 重算。
    /// 未曾 suspend 时无操作。
    public func resumeAfterSelfInstall() {
        guard selfInstallSuspended else { return }
        selfInstallSuspended = false
        log.event("位置", "keep-alive-self-install-resume", [
            "bg": "\(isBackgrounded)"])
        refresh()
    }

    /// 起持续定位（主队列）：只在已获 Always 授权时起；
    /// 未授权时安静失败并留日志——授权由设置页显式请求，
    /// 这里不弹框。已在定位时重复调用无操作。
    public func start() {
        guard manager.authorizationStatus == .authorizedAlways else {
            log.event("位置", "keep-alive-start-failed", ["reason": "not-authorized"])
            return
        }
        guard !isUpdating else { return }
        manager.startUpdatingLocation()
        if keepAliveStartedAt == nil { keepAliveStartedAt = Date() }
        isUpdating = true
        log.event("位置", "keep-alive-start", [
            "accuracy": "reduced",
            "pid": "\(ProcessInfo.processInfo.processIdentifier)"])
        syncLimitTimer()
    }

    /// 停持续定位（主队列）：重复调用无操作。
    public func stop(reason: String = "refresh") {
        let wasUpdating = isUpdating
        let seconds = keepAliveStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        if wasUpdating || keepAliveStartedAt != nil {
            log.event("位置", "keep-alive-stop", [
                "wasUpdating": "\(wasUpdating)",
                "seconds": "\(seconds)",
                "reason": reason])
        }
        keepAliveStartedAt = nil
        isUpdating = false
        limitTimer?.invalidate()
        limitTimer = nil
        // 未在定位时重复调用无操作：不重复调 manager 的停接口，
        // 否则挂起期间的 refresh 会多记一次 stop。
        if wasUpdating {
            manager.stopUpdatingLocation()
        }
    }

    // MARK: - 上限定时器

    /// 上限定时器：起定位时按剩余时间单独排一发，到点停定位并闩锁，
    /// 与音频保活同款。在 refresh 决策后调用，保持与
    /// 当前定位/上限状态一致（改上限、停定位都会在这里重排或取消）。
    private func syncLimitTimer() {
        limitTimer?.invalidate()
        limitTimer = nil
        let limit = limitSeconds
        guard limit > 0, !limitReached, let started = keepAliveStartedAt, isUpdating else { return }
        let remaining = limit - Date().timeIntervalSince(started)
        guard remaining > 0 else { return }
        limitTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.limitTimer = nil
            self.log.event("位置", "keep-alive-limit", ["limitSeconds": "\(Int(limit))"])
            self.limitReached = true
            self.stop(reason: "limit")
        }
    }

    // MARK: - CLLocationManagerDelegate

    /// 授权变化：获 Always 后按当前状态起定位；被收回后停。
    /// 坐标回调故意不实现——保活不需要位置数据。
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        log.event("位置", "keep-alive-auth-change", ["status": "\(manager.authorizationStatus.rawValue)"])
        refresh()
    }

    /// 定位失败：只记日志，不重试、不改状态；下一次 refresh
    /// 按条件重算。
    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        log.event("位置", "keep-alive-error", ["error": error.localizedDescription])
    }
}

/// 后台服务模式开关：音频 / 位置二选一的唯一分流点。
///
/// 所有保活刷新触发点都经 `refresh()`：
/// - 运行中应用集合变化（`MultitaskManager`），
/// - 前后台切换（两保活器各自的观察者调各自的 `refresh()`；
///   非选中者在其 `refresh()` 里自停——音频靠闩锁，
///   位置靠模式自闸），
/// - 设置翻转（本类装的 `UserDefaults.didChangeNotification`
///   观察者——今天音频保活学不到开关翻转：设置绑定只写
///   UserDefaults，不调 `refresh()`，翻转只在下一次事件驱动
///   的 refresh 才生效；本观察者让翻转立即生效，也兑现了
///   音频保活文件头“开关关闭时立即停”的承诺），
/// - 自装挂起 / 恢复（`DependencyContainer` 的 suspender 闭包）。
///
/// 音频闩锁的唯一持有者：`suspendForSelfInstall` 闩锁由
/// “模式 = 位置”与“自装挂起中”两层原因合成——任一层持有
/// 即闩锁音频；两层都松开才恢复。切换模式与自装恢复从此
/// 不会互相误清对方的闩锁。
///
/// 全部方法主队列调用（与两保活器同契约）。
public final class KeepAliveModeSwitch: @unchecked Sendable {

    public static let shared = KeepAliveModeSwitch(
        configuration: Configuration(),
        audio: CZFHostKeepAlive.shared,
        location: LocationKeepAlive.shared
    )

    private let configuration: Configuration
    private let audio: any KeepAliveService
    private let location: LocationKeepAlive

    private var installed = false
    private var observerTokens: [NSObjectProtocol] = []

    /// 模式层闩锁：位置模式时为 true（音频被模式关掉）。
    private var audioLatchedForMode = false
    /// 自装层闩锁：自装武装期间为 true。
    private var selfInstallSuspended = false
    /// 已实际施加到音频保活器上的闩锁态（与单布尔闩锁同步）。
    private var audioLatchApplied = false

    public init(configuration: Configuration, audio: any KeepAliveService, location: LocationKeepAlive) {
        self.configuration = configuration
        self.audio = audio
        self.location = location
    }

    /// 当前模式（未知值回落音频）。
    public var mode: BackgroundServiceMode {
        BackgroundServiceMode(rawMode: configuration.backgroundServiceMode)
    }

    /// 装一次：位置保活器的前后台观察者 + 设置变化观察者。
    /// 音频保活仍由 `LiveStoreApp` 装（`container.keepAlive.install()`）。
    public func install() {
        guard !installed else { return }
        installed = true
        location.install()
        observerTokens.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refresh()
        })
    }

    /// 重算当前模式与总开关：停非选中者，刷新选中者。
    /// 模式 == 音频时音频路径与原来一致（只是前面多
    /// 一次位置 `stop()`——从未起过更新时是空操作）。
    public func refresh() {
        switch mode {
        case .audio:
            setAudioModeLatch(false)
            location.stop()
            audio.refresh()
        case .location:
            setAudioModeLatch(true)
            location.refresh()
        }
    }

    /// 自装武装：两保活器都停；音频闩锁按合成规则施加。
    public func suspendForSelfInstall() {
        guard !selfInstallSuspended else { return }
        selfInstallSuspended = true
        applyAudioLatch()
        location.suspendForSelfInstall()
    }

    /// 自装结束 / 失败：清自装层闩锁；音频只在模式层也
    /// 松开时恢复，位置按当前模式重算。
    public func resumeAfterSelfInstall() {
        guard selfInstallSuspended else { return }
        selfInstallSuspended = false
        applyAudioLatch()
        location.resumeAfterSelfInstall()
    }

    /// 模式层闩锁变化后按合成规则施加 / 解除音频闩锁。
    private func setAudioModeLatch(_ latched: Bool) {
        audioLatchedForMode = latched
        applyAudioLatch()
    }

    /// 合成闩锁 = 模式层 || 自装层；只在边沿处调音频保活器
    /// 的闩锁方法（它自身也有守卫，重复调用无操作）。
    private func applyAudioLatch() {
        let wanted = audioLatchedForMode || selfInstallSuspended
        if wanted && !audioLatchApplied {
            audio.suspendForSelfInstall()
            audioLatchApplied = true
        } else if !wanted && audioLatchApplied {
            audio.resumeAfterSelfInstall()
            audioLatchApplied = false
        }
    }
}
