// DownloadHelper.swift — LiveStore Phase 3 Wave 5：下载引擎（vendor）。
//
// 逐字移植 base（5620f55 / bba2709）`LCDownloadView.swift` 里的
// `DownloadHelper`（不含视图部分），只做边界适配：
// - `LCDownloadStore.shared` → 注入的 `store`；`LCPath` 不直接用。
// - session 由注入的 `URLSessionConfiguration` 创建（默认后台配置，
//   固定标识 `com.livestore.app.download`）；测试注入 ephemeral 配置
//   + URLProtocol 桩。后台 session 的关键性质保留：标识固定，应用
//   退出后传输继续、重进后可重连。
// - `InstallCancelAllNotification` 在本文件定义（base 在 Shared.swift）。
// - 取消前的确认弹窗 `lcConfirmCancelDownload` 是 UI 行为，留 Phase 7。
// - `pendingPhaseLabel` 的文案走标准 i18n（`LS("download.fetching")` /
//   `LS("download.importing")`，xcstrings 双语）。
// 行为逐字保留：单传输槽；暂停用 cancel(byProducingResumeData:) 停车
// 待续；`cancel()` 取消全部并广播；`cancelCurrentJob()` 只取消当前任务；
// 采用启动时未完成的任务（reattach）；进度节流写库（>1s）；HTTP 非 2xx
// 按失败处理；无等待者时完成/中断直接落库。
import Foundation
import UIKit

/// 源行安装阶段（base `LCSourceInstallPhase`）。
public enum LCSourceInstallPhase: Equatable, Sendable {
    case queued
    case downloading
    case installing
}

/// 成功卡内容（base `InstallCompletion`）：新装与更新长得不一样，
// 批量一张卡。
public struct InstallCompletion: Equatable {
    public enum Kind: Equatable {
        case installed
        case updated
        case batch
    }

    public let id = UUID()
    public var kind: Kind
    public var title: String
    public var subtitle: String
    /// 设置时卡片显示“打开”按钮，启动该应用。
    public var bundleID: String? = nil
    /// 有失败的批量卡一直留到被点开。
    public var persistent: Bool = false
    public var hasFailures: Bool = false

    public init(kind: Kind, title: String, subtitle: String, bundleID: String? = nil, persistent: Bool = false, hasFailures: Bool = false) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.bundleID = bundleID
        self.persistent = persistent
        self.hasFailures = hasFailures
    }

    public static func single(name: String, isUpdate: Bool, version: String?, bundleID: String?) -> InstallCompletion {
        if isUpdate {
            return InstallCompletion(
                kind: .updated,
                title: LS("download.updatedTitle"),
                subtitle: version != nil
                    ? String(format: LS("download.updatedTo"), name, version!)
                    : String(format: LS("download.updated"), name),
                bundleID: bundleID)
        }
        return InstallCompletion(
            kind: .installed,
            title: LS("download.completedTitle"),
            subtitle: String(format: LS("download.installed"), name),
            bundleID: bundleID)
    }

    ///  picked IPA 文件不是从任何地方下载的，单独给标题。
    public static func localFile(name: String) -> InstallCompletion {
        InstallCompletion(
            kind: .installed,
            title: LS("download.installCompleteTitle"),
            subtitle: String(format: LS("download.installed"), name))
    }

    public static func batch(done: Int, failed: Int, updates: Int, installs: Int) -> InstallCompletion {
        let counts: String
        if updates > 0 && installs > 0 {
            counts = String(format: LS("download.batchCounts"), updates, installs)
        } else if updates > 0 {
            counts = String(format: LS("download.batchUpdatesOnly"), updates)
        } else if installs > 0 {
            counts = String(format: LS("download.batchInstallsOnly"), installs)
        } else {
            counts = ""
        }
        if failed > 0 {
            return InstallCompletion(
                kind: .batch,
                title: String(format: LS("download.batchPartial"), done, failed),
                subtitle: counts,
                persistent: true,
                hasFailures: true)
        }
        return InstallCompletion(
            kind: .batch,
            title: LS("download.batchCompletedTitle"),
            subtitle: counts)
    }
}

extension NSNotification {
    /// 取消下载同时取消串行安装队列里所有等待任务。
    public static let InstallCancelAllNotification = Notification.Name("InstallCancelAllNotification")
}

/// 下载引擎：单个后台传输槽 + 安装会话状态 + 源行安装阶段。
/// 与 base 相同，`@Published` 状态直接供 UI 观察（Phase 7 接线）。
public final class DownloadHelper: NSObject, ObservableObject {

    @Published public var downloadProgress: Float = 0.0
    @Published public var downloadedSize: Int64 = 0
    @Published public var totalSize: Int64 = 0
    @Published public var isDownloading = false
    @Published public var cancelled = false
    /// 暂停态：传输停了，会话还在。暂停时 `isDownloading` 保持 true。
    @Published public var isPaused = false
    /// 当前下载在浮动进度胶囊里显示的内容；安装流开始前设置。
    @Published public var downloadName: String? = nil
    @Published public var downloadIconURL: URL? = nil
    /// 串行安装会话状态：胶囊在整个会话期间留在屏幕上，而不是在
    /// 每个任务的下载与安装阶段之间消失。
    @Published public var isInstallSessionActive = false
    @Published public var isInstallingPhase = false
    @Published public var queuedInstallCount = 0
    /// 安装阶段的真实解压/签名进度（安装器写，胶囊读同一值）。
    @Published public var installProgressPercentage: Float = 0.0
    /// 安装会话结束时在胶囊位置显示的成功卡。
    @Published public var installCompletion: InstallCompletion? = nil
    /// 源行安装状态（按 bundle ID）：有条目的行显示进度环而不是 GET。
    @Published public var sourceInstallStates: [String: LCSourceInstallPhase] = [:]
    /// 当前占用单传输槽的任务所属 bundle ID；库页续传占用时为 nil。
    public var activeSourceBundleID: String? = nil
    /// `cancelCurrentJob()` 设置：只有正在跑的任务被取消，队列其余不动。
    public private(set) var currentJobCancelled = false

    private var downloadTask: URLSessionDownloadTask?
    private var continuation: UnsafeContinuation<Void, Never>?
    private var activeError: Error? = nil
    /// 活动任务所属的库记录，以及完成文件必须落到的位置。
    @Published public private(set) var activeRecordID: String? = nil
    /// 启动时采用的下载所属 bundle ID：源行继续戴进度环，任务结束且
    /// 无人等待时由这里清掉（队列处理器没跑过它）。
    public private(set) var reattachedBundleID: String? = nil
    private var activeDestination: URL? = nil
    /// 最近一次中断下载的 resume data（从完成错误里取到）。
    public private(set) var lastResumeData: Data? = nil
    private var lastProgressPersist = Date.distantPast
    private var pauseRequested = false
    private var pausedResumeData: Data? = nil
    private var activeURL: URL? = nil

    private let store: LCDownloadStore
    /// 注入的 session 配置；nil 时用默认后台配置。
    private let sessionConfiguration: URLSessionConfiguration?

    /// 一个后台 session，标识固定：旧代码每次下载建随机 UUID 的
    /// session，应用退出后下载永远无法重连；标识固定后系统在
    /// LiveStore 不在时继续传输，重进后 delegate 收到结果。
    public static let backgroundSessionIdentifier = "com.livestore.app.download"
    /// AppDelegate 交来的后台事件完成回调；重进后事件发完调用并清空。
    public static var backgroundEventsCompletionHandler: (() -> Void)? = nil

    private lazy var session: URLSession = {
        let config = sessionConfiguration ?? URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    /// - Parameters:
    ///   - store: 下载包库（记录 / resume data / 进度落库都走它）。
    ///   - sessionConfiguration: 注入的 session 配置；nil 时用默认后台
    ///     配置。测试注入 ephemeral 配置 + URLProtocol 桩。
    public init(store: LCDownloadStore, sessionConfiguration: URLSessionConfiguration? = nil) {
        self.store = store
        self.sessionConfiguration = sessionConfiguration
        super.init()
        reattachToRunningTask()
    }

    /// 上次启动未完成的下载还在后台 session 里跑（应用中途被杀或重启），
    /// 认领它：记录保持“下载中”，结果落进库里。
    private func reattachToRunningTask() {
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            guard self.downloadTask == nil,
                  let task = tasks.compactMap({ $0 as? URLSessionDownloadTask }).first else { return }
            self.downloadTask = task
            self.isDownloading = true
            self.cancelled = false
            self.downloadedSize = task.countOfBytesReceived
            self.totalSize = task.countOfBytesExpectedToReceive
            if self.totalSize > 0 {
                self.downloadProgress = Float(self.downloadedSize) / Float(self.totalSize)
            }
            if let urlStr = task.originalRequest?.url?.absoluteString,
               let record = store.packages.first(where: { !$0.isComplete && $0.sourceURL == urlStr }) {
                self.activeRecordID = record.id
                self.activeDestination = store.fileURL(for: record)
                self.downloadName = record.appName
                self.downloadIconURL = record.iconURL.flatMap { URL(string: $0) }
                if let bundleID = record.bundleID {
                    self.activeSourceBundleID = bundleID
                    self.reattachedBundleID = bundleID
                    self.setSourceInstallState(bundleID, .downloading)
                }
            }
        }
    }

    /// 未完成安装任务数（圆圈角标读这个）：等待数 + 正在跑的 1；
    /// 无下载、无会话时为 0。
    public var remainingTasks: Int {
        guard isDownloading || isInstallSessionActive else { return 0 }
        return queuedInstallCount + 1
    }

    /// 圆圈 / 胶囊在没有百分比时显示的中央文案——绝不是光秃秃的箭头：
    /// - 下载中但尚无总量（"fetching"）
    /// - 安装中但安装器尚未上报进度（"importing"）
    /// - 会话在跑但既不在下载也不在安装（"fetching"）
    /// 有百分比可显示时为 nil。
    public var pendingPhaseLabel: String? {
        if isDownloading {
            return totalSize > 0 ? nil : LS("download.fetching")
        }
        if isInstallingPhase {
            return installProgressPercentage > 0 ? nil : LS("download.importing")
        }
        if isInstallSessionActive {
            return LS("download.fetching")
        }
        return nil
    }

    public func download(url: URL, to: URL, recordID: String? = nil) async throws {
        // 启动时采用的任务正在取同一个 URL：它就是本次下载，不是从零重开。
        if let running = downloadTask, running.originalRequest?.url == url {
            activeError = nil
            lastResumeData = nil
            activeDestination = to
            activeURL = url
            pauseRequested = false
            pausedResumeData = nil
            currentJobCancelled = false
            reattachedBundleID = nil
            await MainActor.run {
                cancelled = false
                isPaused = false
                isDownloading = true
                activeRecordID = recordID
            }
            await withUnsafeContinuation { c in
                continuation = c
            }
            if let activeError {
                throw activeError
            }
            return
        }
        // 启动时采用的任务可能还在跑；新下载接管单槽前先停掉它
        // （记录保持未完成、可续传）。
        if let stale = downloadTask {
            stale.cancel()
            downloadTask = nil
            activeDestination = nil
            await MainActor.run {
                activeRecordID = nil
            }
        }
        activeError = nil
        lastResumeData = nil
        activeDestination = to
        activeURL = url
        pauseRequested = false
        pausedResumeData = nil
        currentJobCancelled = false

        await MainActor.run {
            cancelled = false
            isPaused = false
            downloadProgress = 0.0
            downloadedSize = 0
            totalSize = 0
            isDownloading = true
            activeRecordID = recordID
        }

        await withUnsafeContinuation { c in
            continuation = c
            downloadTask = session.downloadTask(with: url)
            downloadTask?.resume()
        }
        if let activeError {
            throw activeError
        }
    }

    /// 继续一条中断的库下载（下载页）：有 resume data 就续传，否则
    /// 对同一 URL 重新请求。无人等待 continuation——完成只把包登记
    /// 进库，不自动安装。
    public func resumeDownload(record: LCDownloadedPackage) {
        // 单槽在队列下载仅暂停时也被占用（它的等待者还在）。
        guard downloadTask == nil, continuation == nil else { return }
        activeError = nil
        lastResumeData = nil
        activeRecordID = record.id
        activeDestination = store.fileURL(for: record)
        activeURL = record.sourceURL.flatMap { URL(string: $0) }
        pauseRequested = false
        pausedResumeData = nil
        isPaused = false
        cancelled = false
        downloadName = record.appName
        downloadIconURL = record.iconURL.flatMap { URL(string: $0) }
        downloadedSize = record.downloadedBytes
        totalSize = record.totalBytes
        downloadProgress = record.totalBytes > 0 ? Float(record.downloadedBytes) / Float(record.totalBytes) : 0
        isDownloading = true
        if record.hasResumeData,
           let data = try? Data(contentsOf: store.resumeDataURL(for: record)) {
            downloadTask = session.downloadTask(withResumeData: data)
        } else if let sourceURL = record.sourceURL, let url = URL(string: sourceURL) {
            downloadTask = session.downloadTask(with: url)
        }
        downloadTask?.resume()
    }

    /// 暂停活动下载：用产生 resume data 的方式取消任务，但等待者不
    /// 放行、会话不死——完成回调认出是暂停后把 resume data 停好，
    /// `resumePausedDownload()` 再从它重建任务。库记录立即标未完成，
    /// 即使暂停中退出应用，下载页也能继续传。
    public func pauseDownload() {
        guard isDownloading, !isPaused, let downloadTask else { return }
        pauseRequested = true
        isPaused = true
        downloadTask.cancel(byProducingResumeData: { [weak self] data in
            if let data {
                self?.pausedResumeData = data
                self?.lastResumeData = data
            }
        })
    }

    /// 从 resume data 重启暂停的下载；服务器没给 resume data 时从
    /// 原 URL 重来。`download()` 的等待者直接看到新任务的完成。
    public func resumePausedDownload() {
        guard isPaused else { return }
        isPaused = false
        pauseRequested = false
        if let pausedResumeData {
            downloadTask = session.downloadTask(withResumeData: pausedResumeData)
        } else if let activeURL {
            downloadTask = session.downloadTask(with: activeURL)
        }
        pausedResumeData = nil
        downloadTask?.resume()
    }

    // MARK: - Source-row install states

    public func setSourceInstallState(_ bundleID: String, _ phase: LCSourceInstallPhase) {
        sourceInstallStates[bundleID] = phase
    }

    public func clearSourceInstallState(_ bundleID: String) {
        sourceInstallStates[bundleID] = nil
        if activeSourceBundleID == bundleID {
            activeSourceBundleID = nil
        }
    }

    public func clearAllSourceInstallStates() {
        sourceInstallStates = [:]
        activeSourceBundleID = nil
    }

    /// 只取消正在跑（或暂停）的任务——队列其余不动。安装流在检查
    /// cancelled 标志处看到 `currentJobCancelled`，停掉本任务且不报错。
    public func cancelCurrentJob() {
        guard isDownloading || continuation != nil else { return }
        currentJobCancelled = true
        isPaused = false
        pauseRequested = false
        if let downloadTask {
            downloadTask.cancel(byProducingResumeData: { [weak self] data in
                if let data {
                    self?.lastResumeData = data
                }
            })
        } else if let continuation {
            continuation.resume()
            self.continuation = nil
        }
        isDownloading = false
    }

    /// 读并清零单任务取消标志（队列处理器每完成一个任务消费一次）。
    public func consumeCurrentJobCancelled() -> Bool {
        defer { currentJobCancelled = false }
        return currentJobCancelled
    }

    public func cancel() {
        cancelled = true
        isPaused = false
        pauseRequested = false
        clearAllSourceInstallStates()
        if let downloadTask {
            // 产生 resume data，让下载页以后可以继续传；完成回调
            // 捕获它并放行等待者。
            downloadTask.cancel(byProducingResumeData: { [weak self] data in
                if let data {
                    self?.lastResumeData = data
                }
            })
        } else if let continuation {
            continuation.resume()
            self.continuation = nil
        }
        isDownloading = false
        // 取消下载同时取消串行安装队列里所有等待的安装；应用列表
        // 观察到广播后排空待处理任务，正在跑的任务经 cancelled 标志自停。
        NotificationCenter.default.post(name: NSNotification.InstallCancelAllNotification, object: nil)
    }
}

extension DownloadHelper: URLSessionDownloadDelegate {
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard downloadTask == self.downloadTask else { return }
        downloadedSize = totalBytesWritten
        totalSize = totalBytesExpectedToWrite
        downloadProgress = totalBytesExpectedToWrite > 0 ? Float(totalBytesWritten) / Float(totalBytesExpectedToWrite) : 0
        // 让库记录的进度大致跟上，中断时显示真实数字（节流：每次
        // persist 都重写 index 文件）。
        if let activeRecordID, Date().timeIntervalSince(lastProgressPersist) > 1 {
            lastProgressPersist = Date()
            store.updateProgress(id: activeRecordID, downloadedBytes: totalBytesWritten, totalBytes: totalBytesExpectedToWrite)
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloadTask == self.downloadTask, let destination = activeDestination else { return }
        // HTTP 错误即使有 body 也是失败。
        if let httpResponse = downloadTask.response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
            activeError = NSError(domain: "", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP Error: \(httpResponse.statusCode)"])
            return
        }
        // 回调返回后临时文件即被删除——同步移进库里。
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
        } catch {
            activeError = error
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let finishedTask = task as? URLSessionDownloadTask, finishedTask == downloadTask else { return }
        // 暂停产生的完成：把传输停好而不是结束下载。等待者继续等，
        // 记录标未完成并带上 resume data，`resumePausedDownload()`
        // 再重建任务。（error == nil 表示暂停落下前下载已完成——
        // 正常走完；cancelled 表示关闭按钮抢在暂停前面——同样正常。）
        if pauseRequested, !cancelled, let error {
            if let resumeData = (error as NSError).userInfo["NSURLSessionDownloadTaskResumeData"] as? Data {
                pausedResumeData = resumeData
                lastResumeData = resumeData
            }
            downloadTask = nil
            if let activeRecordID {
                store.markPartial(id: activeRecordID, downloadedBytes: downloadedSize, totalBytes: totalSize, resumeData: lastResumeData)
            }
            return
        }
        pauseRequested = false
        pausedResumeData = nil
        isPaused = false
        isDownloading = false
        downloadTask = nil
        let recordID = activeRecordID
        activeRecordID = nil
        activeDestination = nil
        activeURL = nil

        if let error {
            let nsError = error as NSError
            // 该 userInfo 键的桥接 Swift 常量在本 SDK 不可见，其字符串值是稳定的。
            if let resumeData = nsError.userInfo["NSURLSessionDownloadTaskResumeData"] as? Data {
                lastResumeData = resumeData
            }
            if cancelled {
                // 用户取消对等待者不是错误；安装流看 cancelled 标志。
            } else if currentJobCancelled {
                // 源行单任务取消同样不是错误；流程看标志。
            } else if activeError == nil {
                activeError = error
            }
            // 无人等待（库页续传 / 采用的任务）：直接记中断。
            if continuation == nil, let recordID {
                store.markPartial(id: recordID, downloadedBytes: downloadedSize, totalBytes: totalSize, resumeData: lastResumeData)
            }
        } else if activeError == nil {
            // 干净完成且无人等待：登记它。
            if continuation == nil, let recordID {
                store.markCompleted(id: recordID)
            }
        } else if continuation == nil, let recordID {
            // 例如 HTTP 错误 body 照常“下载”完了。
            store.markPartial(id: recordID, downloadedBytes: downloadedSize, totalBytes: totalSize, resumeData: nil)
        }

        // 采用的下载结束且无人等待时源行进度环会留下（队列处理器只清
        // 它跑过的任务的环，这个任务它没跑过；中途被任务认领的，标记
        // 已是 nil，处理器负责清）。
        if continuation == nil, let reattachedBundleID {
            clearSourceInstallState(reattachedBundleID)
            self.reattachedBundleID = nil
        }

        if let continuation {
            continuation.resume()
            self.continuation = nil
        }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        if let handler = Self.backgroundEventsCompletionHandler {
            Self.backgroundEventsCompletionHandler = nil
            handler()
        }
    }
}
