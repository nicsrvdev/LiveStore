// CZFHostKeepAlive.swift — LiveStore Phase 3 Wave 6：宿主侧无声音频保活（vendor）。
//
// 逐字移植 base（5620f55 / bba2709）`CZFHostKeepAlive.swift`，只做边界适配：
// - `LCPath` → 注入的 `RuntimePaths`（日志/状态目录在 App Group 内，
//   `CZFKeepAlive/`；tweak 文件夹走 `tweakPath` / `lcGroupTweakPath`）。
// - 开关与上限走 `Configuration`（`LCKeepAliveEnabled` 默认开、
//   `LCKeepAliveLimitMinutes` 默认 0、看门狗默认开、日志默认开；
//   与 base 行为一致。注意：Phase 1 的 `lcKeepAliveWatchdogEnabled`
//   默认值曾为 false，Wave 6 改为 true——base 的 `watchdogEnabled`
//   是“键缺省 = 开”。）
// - `CZFKeepAliveLog` 由静态枚举改为实例类（目录可注入，测试用临时目录）。
// - 游客判定只读 `MultitaskManager` 的容器注册表与系统场景数，
//   绝不碰 UI 耦合的多任务管理器（base 文件头的适配说明，原样保留）。
// - 游客模块部署（`syncGuestModule`）：文件部署（base64 解码 → 两个
//   Tweaks 文件夹）保留；签名一步（`LCUtils.signTweaks`）需运行时核心，
//   推迟到 Wave L——未签名时不记录摘要，Wave L 会重签。b64 资源本身
//   由构建流程在 Wave L 产出（base 的 workflow 从 `BundledTweaks/`
//   编译 dylib 再 base64 进包）；资源缺失时按 base 行为记
//   `deploy-failed`，不报错。
// - `refresh()` 的播/停决策抽成纯函数 `shouldPlay(...)`（可测试）；
//   音频本身（AVAudioPlayer 静音循环 + 后台任务 + 看门狗）只在真机
//   验证，测试不播真音频。
// 只在“开关开 + 有游客在跑 + 宿主已切后台”三者同时满足时播放；
// 宿主回前台、最后一个游客退出、开关关闭时立即停。
import AVFoundation
import CryptoKit
import Darwin
import Foundation
import UIKit

/// 保活诊断日志：宿主、游客与 LC 自己都往
/// `<appGroup>/CZFKeepAlive/keepalive.log` 里写，格式
/// `MM-dd HH:mm:ss Tag · event k=v ...`。游客侧 dylib 写同一份文件、
/// 同一格式（Wave L）。
public final class CZFKeepAliveLog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "czf.keepalive.log")
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    public let directory: URL
    private let fileManager: FileManager
    private let configuration: Configuration

    public var fileURL: URL {
        directory.appendingPathComponent("keepalive.log")
    }

    /// 日志开关：关了就一行都不写。键缺省 = 开。
    public var isEnabled: Bool {
        configuration.lcKeepAliveLogEnabled
    }

    public init(directory: URL, configuration: Configuration, fileManager: FileManager = .default) {
        self.directory = directory
        self.configuration = configuration
        self.fileManager = fileManager
    }

    public func event(_ tag: String, _ event: String, _ details: [String: String] = [:]) {
        guard isEnabled else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let url = fileURL
            try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let suffix = details.keys.sorted().compactMap { key in details[key].map { "\(key)=\($0)" } }.joined(separator: " ")
            let line = "\(formatter.string(from: Date())) \(tag) · \(event)\(suffix.isEmpty ? "" : " " + suffix)\n"
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// 日志有上限：超过 512 KB 只留最后 200 行。
    public func trimIfNeeded() {
        queue.async { [weak self] in
            guard let self else { return }
            let url = fileURL
            guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.intValue, size > 512 * 1024,
                  let content = try? String(contentsOf: url, encoding: .utf8) else { return }
            let lines = content.components(separatedBy: "\n").suffix(200)
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// 等日志队列写完（测试用；生产代码不调）。
    public func flushForTests() {
        queue.sync {}
    }
}

/// 宿主侧无声音频保活：宿主切后台时若有游客在跑，让宿主自己播一段
/// 静音，宿主进程保持运行，游客所在的 LiveProcess Extension 才不被
/// 系统回收。与游客侧 CZFKeepAlive.dylib 同一套配方（8kHz 单声道静音
/// 循环 + 看门狗），但跑在宿主进程里：覆盖所有游客（含 dontInject、没挂
/// 保活夹的），不依赖游客侧插件。开关与游客侧保活共用
/// LCKeepAliveEnabled（默认开）。
public final class CZFHostKeepAlive: @unchecked Sendable {

    public static let shared = CZFHostKeepAlive(configuration: Configuration(), paths: RuntimePaths())

    private let configuration: Configuration
    private let paths: RuntimePaths
    private let log: CZFKeepAliveLog

    private var player: AVAudioPlayer?
    private var watchdog: Timer?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var isBackgrounded = false
    private var installed = false
    private var playStartedAt: Date?
    /// 保活上限闩锁：本轮后台播满上限后置位，refresh 不再重起；
    /// 回前台时清零，下一轮后台重新计时。
    private var limitReached = false
    /// 自装挂起闩锁（P8-036）：自装武装期间置位，refresh
    /// 不再起播（静音音频 + 本类 background task 会让进程
    /// 挂不住、与系统替换打架）；安装结束 / 失败后由
    /// resumeAfterSelfInstall 清除。进程被系统替换时新进程
    /// 闩锁天然为 false，install() 照常自恢复。
    private var selfInstallSuspended = false

    /// 上限定时器：与看门狗分开的一次性定时，到上限整点触发停播，
    /// 不受看门狗间隔越拉越长的影响。
    private var limitTimer: Timer?
    /// 上一轮保活的收尾（状态面板用）：结束时间、持续秒数、原因。
    private var lastStopAt: Date?
    private var lastStopSeconds: TimeInterval = 0
    private var lastStopReason = ""
    // block 观察者返的 token 必须留住——NotificationCenter 不强持有
    // 它，丢掉就当场注销。
    private var observerTokens: [NSObjectProtocol] = []

    /// 保活日志目录：`<appGroup>/CZFKeepAlive/`。
    public var logDirectory: URL {
        paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true)
    }

    public init(configuration: Configuration, paths: RuntimePaths, log: CZFKeepAliveLog? = nil) {
        self.configuration = configuration
        self.paths = paths
        self.log = log ?? CZFKeepAliveLog(
            directory: paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true),
            configuration: configuration
        )
    }

    // MARK: - 纯决策（可测试，不碰音频）

    /// 播/停决策：开关开 + 有游客在跑 + 宿主已切后台 + 本轮未播满上限。
    public static func shouldPlay(enabled: Bool, guestsRunning: Bool, isBackgrounded: Bool, limitReached: Bool) -> Bool {
        enabled && guestsRunning && isBackgrounded && !limitReached
    }

    /// 看门狗间隔（按本轮已保活时长，越久越慢）：前 2 分钟 15 秒，
    /// 2–5 分钟 30 秒，5–10 分钟 45 秒，10 分钟以上 60 秒。
    public static func watchdogInterval(elapsed: TimeInterval) -> TimeInterval {
        switch elapsed {
        case ..<120: return 15
        case ..<300: return 30
        case ..<600: return 45
        default: return 60
        }
    }

    /// 保活上限（秒）：0 = 不限。设置键存分钟。
    public var limitSeconds: TimeInterval {
        let minutes = configuration.lcKeepAliveLimitMinutes
        return minutes > 0 ? TimeInterval(minutes * 60) : 0
    }

    public var watchdogEnabled: Bool {
        // Wave 4a：开发者「禁用 LiveProcess 看门狗终止」
        // （BKNoWatchdogs）与保活看门狗开关叠加，任一禁用即不终止。
        configuration.lcKeepAliveWatchdogEnabled && !configuration.bkNoWatchdogs
    }

    /// 1 秒静音 WAV（8000Hz 单声道 16bit PCM），与游客侧
    /// CZFKeepAlive.m 同配方。
    public static func silentWAVData() -> Data {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let dataSize = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let chunkSize = 36 + dataSize
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = sampleRate * UInt32(blockAlign)
        var data = Data()
        func append<T>(_ value: T) {
            var v = value
            data.append(Data(bytes: &v, count: MemoryLayout<T>.size))
        }
        data.append("RIFF".data(using: .ascii)!)
        append(chunkSize)
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        append(UInt32(16))
        append(UInt16(1))
        append(channels)
        append(sampleRate)
        append(byteRate)
        append(blockAlign)
        append(bitsPerSample)
        data.append("data".data(using: .ascii)!)
        append(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    // MARK: - 安装与刷新

    /// App 启动时调一次：装后台/前台/音频中断观察者（主队列）。
    public func install() {
        guard !installed else { return }
        installed = true
        isBackgrounded = UIApplication.shared.applicationState == .background
        log.trimIfNeeded()
        log.event("宿主", "keep-alive-install", [
            "state": "\(UIApplication.shared.applicationState.rawValue)",
            "enabled": "\(configuration.lcKeepAliveEnabled)",
            "pid": "\(ProcessInfo.processInfo.processIdentifier)"])
        // 把当前上限/日志开关同步给游客侧（config.plist），保证用户
        // 从没动过新设置时游客读到的也是现值。
        Self.writeGuestConfig(logDirectory: logDirectory, configuration: configuration)
        writeState()
        let center = NotificationCenter.default
        observerTokens.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.log.event("宿主", "keep-alive-notify", ["name": "didEnterBackground"])
            self?.isBackgrounded = true
            self?.refresh()
        })
        observerTokens.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.log.event("宿主", "keep-alive-notify", ["name": "willEnterForeground"])
            self?.isBackgrounded = false
            self?.limitReached = false
            self?.refresh()
        })
        // 提前启动：上滑切 App 时 WillResignActive 先于 DidEnterBackground，
        // 这里就先播，切后台时音频会话已经是激活态。
        observerTokens.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.log.event("宿主", "keep-alive-notify", ["name": "willResignActive"])
            self?.isBackgrounded = true
            self?.refresh()
        })
        observerTokens.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.log.event("宿主", "keep-alive-notify", ["name": "didBecomeActive"])
            self?.isBackgrounded = false
            self?.limitReached = false
            self?.refresh()
        })
        observerTokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self = self else { return }
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else {
                self.log.event("宿主", "keep-alive-notify", ["name": "interruption", "type": "unknown"])
                return
            }
            self.log.event("宿主", "keep-alive-notify", ["name": "interruption", "type": type == .began ? "began" : "ended"])
            guard type == .ended else { return }
            self.refresh()
        })
        // 音频服务丢了/重置了（mediaserverd 崩了重起等），播放器会静默
        // 停掉且不发 interruption——直接听这两个通知，丢了就重起。
        observerTokens.append(center.addObserver(forName: AVAudioSession.mediaServicesWereLostNotification, object: nil, queue: .main) { [weak self] _ in
            self?.log.event("宿主", "keep-alive-notify", ["name": "mediaServicesLost"])
            self?.refresh()
        })
        observerTokens.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            self?.log.event("宿主", "keep-alive-notify", ["name": "mediaServicesReset"])
            self?.refresh()
        })
    }

    /// 开关/游客数/前后台任一变化时调：重算该不该播（主队列）。
    /// 游客判定只读 MultitaskManager 的容器注册表与系统场景数——
    /// 绝不能在这里碰 UI 耦合的多任务管理器（见文件头说明）。
    public func refresh() {
        // Wave 4a：用户自定义「后台服务」总开关与保活开关叠加，
        // 任一关即不播静音音频保活。
        let enabled = configuration.lcKeepAliveEnabled
            && configuration.isBackgroundServiceEnabled
        // 虚拟模式：注册表里有容器即有游客。原生模式：游客是独立
        // 场景，主场景之外多一个即有游客。
        let multitasking = MultitaskManager.isMultitasking()
        let sceneCount = UIApplication.shared.connectedScenes.count
        let guestsRunning = multitasking || sceneCount > 1
        // 保活上限：本轮已播满就闩锁，refresh 不再重起（整点停播由
        // 上限定时器负责，这里是事件驱动路径的同一道闸）。
        if !limitReached, limitSeconds > 0, let started = playStartedAt,
           Date().timeIntervalSince(started) >= limitSeconds {
            limitReached = true
        }
        // 自装挂起闩锁叠加：武装期间绝不起播（P8-036）。
        let decision = Self.shouldPlay(enabled: enabled, guestsRunning: guestsRunning, isBackgrounded: isBackgrounded, limitReached: limitReached)
            && !selfInstallSuspended
        log.event("宿主", "keep-alive-refresh", [
            "enabled": "\(enabled)",
            "guests": "\(guestsRunning)",
            "multitask": "\(multitasking)",
            "scenes": "\(sceneCount)",
            "bg": "\(isBackgrounded)",
            "playing": "\(player?.isPlaying ?? false)",
            "limitReached": "\(limitReached)",
            "decision": decision ? "start" : "stop"])
        if decision {
            start()
        } else {
            stop()
        }
        syncLimitTimer()
    }

    /// 自装挂起前停保活（P8-036，主队列调用）：置闩锁并
    /// 立即停播 / 撤看门狗 / 结束本类 background task，让
    /// 进程能被 suspend 挂起到桌面、被系统正常替换。
    /// 重复调用无操作。
    public func suspendForSelfInstall() {
        guard !selfInstallSuspended else { return }
        selfInstallSuspended = true
        log.event("宿主", "keep-alive-self-install-suspend", [
            "playing": "\(player?.isPlaying ?? false)"])
        stop(reason: "selfInstall")
    }

    /// 自装结束 / 失败后恢复保活（P8-036，主队列调用）：
    /// 清闩锁并按当前前后台 / 游客状态 refresh 重算。
    /// 未曾 suspend 时无操作。
    public func resumeAfterSelfInstall() {
        guard selfInstallSuspended else { return }
        selfInstallSuspended = false
        log.event("宿主", "keep-alive-self-install-resume", [
            "bg": "\(isBackgrounded)"])
        refresh()
    }

    /// 后台任务第二通道：音频被打断时先顶住，过期时重开音频并续一个新任务。
    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            guard let self else { return }
            self.log.event("宿主", "keep-alive-bgtask-expire", ["id": "\(self.backgroundTask.rawValue)", "bg": "\(self.isBackgrounded)"])
            UIApplication.shared.endBackgroundTask(self.backgroundTask)
            self.backgroundTask = .invalid
            if self.isBackgrounded { self.start() }
        }
        log.event("宿主", "keep-alive-bgtask-begin", ["id": "\(backgroundTask.rawValue)"])
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        log.event("宿主", "keep-alive-bgtask-end", ["id": "\(backgroundTask.rawValue)"])
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func start() {
        beginBackgroundTask()
        if watchdog == nil { armWatchdog() }
        if let player = player, player.isPlaying { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            let created = player == nil
            if created {
                player = try AVAudioPlayer(data: Self.silentWAVData())
                player?.numberOfLoops = -1
                player?.volume = 0.0
                player?.prepareToPlay()
            }
            player?.play()
            if playStartedAt == nil { playStartedAt = Date() }
            log.event("宿主", "keep-alive-start", [
                "created": "\(created)",
                "playing": "\(player?.isPlaying ?? false)",
                "currentTime": "\(player?.currentTime ?? -1)",
                "pid": "\(ProcessInfo.processInfo.processIdentifier)"])
        } catch {
            // 宿主保活绝不能拖垮宿主：起不来就安静失败（但要留日志）。
            log.event("宿主", "keep-alive-start-failed", ["error": error.localizedDescription])
            return
        }
        syncLimitTimer()
        writeState()
    }

    // MARK: - 看门狗（自适应变慢）与上限定时器

    /// 看门狗只作兜底：主因（中断结束、音频服务丢/重置、前后台切换）
    /// 都已有通知直接触发 refresh() 重起；这表防通知没覆盖到的漏网
    /// 情况。看门狗可关（设置项），关了就没有自动恢复，心跳也停。
    /// 保活上限不归看门狗管：下面有独立的一次性定时器整点触发。
    private func armWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
        guard watchdogEnabled else { return }
        let interval = Self.watchdogInterval(elapsed: playStartedAt.map { Date().timeIntervalSince($0) } ?? 0)
        watchdog = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.watchdogTick()
        }
        watchdog?.tolerance = interval * 0.2
        log.event("宿主", "keep-alive-watchdog-armed", ["interval": "\(Int(interval))"])
    }

    private func watchdogTick() {
        watchdog = nil
        // 只在真后台才动作：applicationState 才是真后台。
        let inBg = UIApplication.shared.applicationState == .background
        let playing = player?.isPlaying ?? false
        log.event("宿主", "keep-alive-watchdog", [
            "state": "\(UIApplication.shared.applicationState.rawValue)",
            "playing": "\(playing)",
            "currentTime": "\(player?.currentTime ?? -1)",
            "action": (inBg && !playing) ? "restart" : "none"])
        writeState()
        if inBg && !playing {
            start()
        } else if inBg {
            armWatchdog()
        }
    }

    /// 上限定时器：起播时按剩余时间单独排一发，到点停播并闩锁，
    /// 与看门狗间隔无关、整点触发。在 refresh 决策后调用，保持与
    /// 当前播放/上限状态一致（改上限、停播都会在这里重排或取消）。
    private func syncLimitTimer() {
        limitTimer?.invalidate()
        limitTimer = nil
        let limit = limitSeconds
        guard limit > 0, !limitReached, let started = playStartedAt, player?.isPlaying == true else { return }
        let remaining = limit - Date().timeIntervalSince(started)
        guard remaining > 0 else { return }
        limitTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.limitTimer = nil
            self.log.event("宿主", "keep-alive-limit", ["limitSeconds": "\(Int(limit))"])
            self.limitReached = true
            self.stop(reason: "limit")
        }
    }

    private func stop(reason: String = "refresh") {
        let wasPlaying = player?.isPlaying ?? false
        let seconds = playStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        if wasPlaying || playStartedAt != nil {
            log.event("宿主", "keep-alive-stop", [
                "wasPlaying": "\(wasPlaying)",
                "seconds": "\(seconds)",
                "reason": reason,
                "bg": "\(isBackgrounded)"])
            lastStopAt = Date()
            lastStopSeconds = seconds
            lastStopReason = reason
        }
        playStartedAt = nil
        watchdog?.invalidate()
        watchdog = nil
        limitTimer?.invalidate()
        limitTimer = nil
        player?.pause()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        endBackgroundTask()
        writeState()
    }

    // MARK: - 开关与游客模块部署

    /// 保活总开关：写键 + 同步游客 dylib + 刷新宿主保活。
    public static func setEnabled(_ enabled: Bool, configuration: Configuration, paths: RuntimePaths) {
        configuration.lcKeepAliveEnabled = enabled
        shared.log.event("LC", "keep-alive-setting", ["enabled": "\(enabled)"])
        syncGuestModule(enabled: enabled, paths: paths, configuration: configuration)
        shared.refresh()
    }

    /// 保活上限（分钟）。
    public static func setLimitMinutes(_ minutes: Int, configuration: Configuration, paths: RuntimePaths) {
        configuration.lcKeepAliveLimitMinutes = minutes
        shared.log.event("LC", "keep-alive-setting", ["limitMinutes": "\(minutes)"])
        writeGuestConfig(logDirectory: paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true), configuration: configuration)
        // 正在播且已超过新上限时，refresh 里的闸会立刻停掉。
        shared.refresh()
    }

    public static func setLogEnabled(_ enabled: Bool, configuration: Configuration, paths: RuntimePaths) {
        configuration.lcKeepAliveLogEnabled = enabled
        writeGuestConfig(logDirectory: paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true), configuration: configuration)
        if enabled {
            shared.log.event("LC", "keep-alive-setting", ["logEnabled": "true"])
        }
    }

    /// 看门狗开关：关掉时宿主立刻撤下自己的看门狗；
    /// 游客在下一次起播/轮次读到新配置后跟随。
    public static func setWatchdogEnabled(_ enabled: Bool, configuration: Configuration, paths: RuntimePaths) {
        configuration.lcKeepAliveWatchdogEnabled = enabled
        shared.log.event("LC", "keep-alive-setting", ["watchdogEnabled": "\(enabled)"])
        writeGuestConfig(logDirectory: paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true), configuration: configuration)
        shared.writeState()
    }

    /// 游客侧配置：写进与日志同目录的 config.plist，游客 dylib 在
    /// 加载、起播和看门狗轮次里读（上限秒数 + 日志开关 + 看门狗
    /// 开关）——游客进程读不到宿主的 defaults，只能走文件。
    public static func writeGuestConfig(logDirectory: URL, configuration: Configuration) {
        try? FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let limit = configuration.lcKeepAliveLimitMinutes > 0
            ? TimeInterval(configuration.lcKeepAliveLimitMinutes * 60) : 0
        let config: [String: Any] = [
            "limitSeconds": limit,
            "logEnabled": configuration.lcKeepAliveLogEnabled,
            "watchdogEnabled": configuration.lcKeepAliveWatchdogEnabled && !configuration.bkNoWatchdogs,
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0) {
            try? data.write(to: logDirectory.appendingPathComponent("config.plist"), options: .atomic)
        }
    }

    // MARK: - 保活状态（每进程一份 JSON，设置页汇总）

    /// 状态目录：`<appGroup>/CZFKeepAlive/state/`。宿主写
    /// keepalive-host.json，每个游客写 keepalive-<bundle>.json；
    /// 起播、停播、看门狗轮次时更新（beat = 最近一次更新时刻，
    /// 面板据此判断进程还活着没）。文件名固定，进程重启覆盖同一
    /// 份，文件数天然封顶。
    public var stateDirectory: URL {
        logDirectory.appendingPathComponent("state", isDirectory: true)
    }

    public func writeState() {
        let dir = stateDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date().timeIntervalSince1970
        let state: [String: Any] = [
            "v": 1,
            "pid": ProcessInfo.processInfo.processIdentifier,
            "role": "host",
            "bundle": Bundle.main.bundleIdentifier ?? "",
            "name": "",
            "playing": player?.isPlaying ?? false,
            "background": isBackgrounded,
            "enabled": configuration.lcKeepAliveEnabled,
            "limitSeconds": limitSeconds,
            "watchdog": watchdogEnabled,
            "timedOut": limitReached,
            "playStart": playStartedAt?.timeIntervalSince1970 ?? 0,
            "beat": now,
            "lastEnd": lastStopAt?.timeIntervalSince1970 ?? 0,
            "lastSeconds": lastStopSeconds,
            "lastReason": lastStopReason,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: state) {
            try? data.write(to: dir.appendingPathComponent("keepalive-host.json"), options: .atomic)
        }
    }

    /// 设置页读全部进程的状态：先清僵尸（pid 已死、或文件超过
    /// 24 小时没更新），再解析每份 JSON。宿主排第一，其余按
    /// bundle 排序。
    public static func readAllStates(logDirectory: URL) -> [[String: Any]] {
        let dir = logDirectory.appendingPathComponent("state", isDirectory: true)
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        var states: [[String: Any]] = []
        for name in names where name.hasPrefix("keepalive-") && name.hasSuffix(".json") {
            let url = dir.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            var state = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let pid = (state?["pid"] as? NSNumber)?.intValue ?? 0
            let dead = pid > 0 && pid != ProcessInfo.processInfo.processIdentifier && kill(pid_t(pid), 0) != 0 && errno == ESRCH
            let stale = modified.map { Date().timeIntervalSince($0) > 24 * 3600 } ?? false
            if dead || stale || state == nil {
                try? fm.removeItem(at: url)
                continue
            }
            state!["file"] = name
            states.append(state!)
        }
        return states.sorted {
            let a = ($0["role"] as? String) == "host" ? 0 : 1
            let b = ($1["role"] as? String) == "host" ? 0 : 1
            if a != b { return a < b }
            return (($0["bundle"] as? String) ?? "") < (($1["bundle"] as? String) ?? "")
        }
    }

    /// 游客侧 CZFKeepAlive.dylib 的部署。构建产物以 base64 文本形式
    /// 放在 App 包里（散装 dylib 会被装机重签改坏加载命令），这里解码
    /// 后写进两个 Tweaks 文件夹并签名；关开关时移除，游客就不再加载它。
    /// Wave 6 只做文件部署；签名一步需运行时核心（`LCUtils.signTweaks`），
    /// 推迟到 Wave L——未签名时不记录摘要，Wave L 会重签。
    /// b64 资源由构建流程在 Wave L 产出；资源缺失时按 base 行为记
    /// `deploy-failed`，不报错。
    public static func syncGuestModule(enabled: Bool, paths: RuntimePaths, configuration: Configuration) {
        let folders = [paths.tweakPath, paths.lcGroupTweakPath]
        let fm = FileManager.default
        let log = CZFKeepAliveLog(
            directory: paths.lcGroupDocPath.appendingPathComponent("CZFKeepAlive", isDirectory: true),
            configuration: configuration
        )
        if !enabled {
            for folder in folders {
                let dest = folder.appendingPathComponent("CZFKeepAlive.dylib")
                let existed = fm.fileExists(atPath: dest.path)
                try? fm.removeItem(at: dest)
                log.event("LC", "deploy-remove", ["folder": folder.lastPathComponent, "existed": "\(existed)"])
            }
            return
        }
        guard let b64URL = Bundle.main.url(forResource: "CZFKeepAlive.dylib", withExtension: "b64"),
              let b64Data = try? Data(contentsOf: b64URL),
              let data = Data(base64Encoded: b64Data, options: .ignoreUnknownCharacters) else {
            log.event("LC", "deploy-failed", ["reason": "resource-missing-or-undecodable"])
            return
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let alreadySigned = UserDefaults.standard.string(forKey: "CZFKeepAliveSignedDigest") == digest
        log.event("LC", "deploy", ["bytes": "\(data.count)", "alreadySigned": "\(alreadySigned)"])
        for folder in folders {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let dest = folder.appendingPathComponent("CZFKeepAlive.dylib")
            let existing = try? Data(contentsOf: dest)
            var updated = false
            if existing != data {
                // 先写临时文件再换位，写失败时旧文件原样保留。
                let tmp = dest.appendingPathExtension("tmp")
                try? fm.removeItem(at: tmp)
                if (try? data.write(to: tmp)) != nil {
                    try? fm.removeItem(at: dest)
                    try? fm.moveItem(at: tmp, to: dest)
                    updated = true
                }
            }
            log.event("LC", "deployed", ["folder": folder.lastPathComponent, "updated": "\(updated)"])
        }
        // 签名推迟到 Wave L：这里不记录摘要，Wave L 会重签。
        log.event("LC", "sign-tweaks", ["deferred": "wave-l"])
    }
}
