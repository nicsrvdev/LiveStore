import Foundation
import Security
import SwiftUI
import UIKit

// MARK: - GuestAppSettingsViewModel（客人应用设置，P8 客人设置页）
//
// 对齐原版 LC App Settings / LCContainerView 的全部功能，后端
// 口径：
// - 应用级设置经 `LCAppInfo`（Runtime/GuestModel）公开 setter
//   写入（setter 自带 save，含 doUseLCBundleId 改 Info.plist、
//   dontInjectTweakLoader 重置 patch revision、spoofSDKVersion
//   探测 SDK、classicMode 缓存等副作用）；`GuestAppRecord`
//   未解析的字段（helperProcessesSupport / hideLiveStore /
//   orientationLock / selectedLanguage / is32bit 等）直接读
//   bundle 内 `LCAppInfo.plist`，不改 Runtime/ 下文件。
// - 默认容器经 `LCAppInfo.dataUUID` setter 写回；容器列表
//   直写 plist 后立即重建 LCAppInfo 刷新缓存，避免下一次
//   setter 的 save 用旧 LCContainers 覆盖。
// - 容器自身字段（改名 / 独立 AppGroup / 伪造 IDFV）写容器
//   目录的 `LCContainerInfo.plist`，保留其余键（含
//   keychainGroupId / appIdentifier 提示值，S5 口径不变）。
// - 新建 / 外部 / 未使用容器按原版格式落盘：新建与外部空
//   文件夹分配未占用钥匙串组（GuestContainerProvisioner
//   公开的 freeKeychainGroupId），外部容器存 security-scoped
//   bookmark（原版 LCUtils.bookmark 同款 options 1<<11）。
// - 转换共享 / 私有无后端移动 API（原版 moveFilesAtomically
//   与 AltStore-like / multiLC 判定均未 vendored，且首页 DB
//   的 isShared 同步不在本页可达范围），视图层诚实禁用并
//   注明，不假装可达。
// - 强制重新签名走契约 `runtimeService.forceResignGuest(
//   bundleID:)`（W4 实现）；runtimeService 为 nil 时如实报错。
// - 客人偏好（Settings.bundle）读写容器
//   `Library/Preferences/<suite>.plist` 文件本身，不用原版
//   私有 `_init(withSuiteName:container:)`；客人未运行时
//   cfprefsd 不持有该域，落盘即生效口径与原版一致。

extension Notification.Name {
    /// 客人设置里改了某应用的隐藏状态（userInfo 带
    /// bundleID / hidden，见 `GuestAppHiddenChange`）。
    /// 首页收到后就地更新列表行，图标与底部计数即时
    /// 联动，不等 sheet 关闭重载 / 切后台回前台。
    static let guestAppHiddenDidChange = Notification.Name(
        "LiveStore.guestAppHiddenDidChange"
    )
}

/// 客人隐藏状态变更广播的载荷编解码（纯逻辑，单测钉死）。
enum GuestAppHiddenChange {
    static let bundleIDKey = "bundleID"
    static let hiddenKey = "hidden"

    static func post(bundleID: String, hidden: Bool) {
        NotificationCenter.default.post(
            name: .guestAppHiddenDidChange,
            object: nil,
            userInfo: [bundleIDKey: bundleID, hiddenKey: hidden]
        )
    }

    static func parse(
        _ notification: Notification
    ) -> (bundleID: String, hidden: Bool)? {
        guard let bundleID = notification.userInfo?[bundleIDKey] as? String,
              !bundleID.isEmpty,
              let hidden = notification.userInfo?[hiddenKey] as? Bool
        else { return nil }
        return (bundleID, hidden)
    }
}

/// 32 位模拟器候选（带 LC32BitTranslationLayer 的客人应用）。
struct GuestEmulatorCandidate: Identifiable, Equatable {
    let name: String
    /// 相对包路径（selected32BitEmulator 落盘值）。
    let bundlePath: String
    var id: String { bundlePath }
}

/// 客人应用设置页的视图模型。全部状态在主线程，写失败
/// 回滚到落盘值并弹窗 + 记日志，写成功给就近反馈。
@MainActor
final class GuestAppSettingsViewModel: ObservableObject {

    /// 钥匙串组总数上限（原版 keychainAccessGroupCount）：
    /// 容器数达到上限时不再允许新增。
    static let containerLimit =
        GuestContainerProvisioner.keychainAccessGroupCount

    let app: GuestAppRecord
    private let containerService: (any ContainerService)?
    private let runtimeService: (any RuntimeService)?
    /// 数据库（隐藏状态同步用）：首页列表 isHidden 是
    /// 数据库与客人 plist 的 OR 合并，只写 plist 时取消
    /// 隐藏会被数据库旧值盖回，故隐藏开关须两处同写
    /// （与原首页长按隐藏同口径）。nil 时只写 plist 并
    /// 广播，首页就地更新仍即时生效。
    private let database: DatabaseStack?
    private let paths: RuntimePaths
    private var appInfo: LCAppInfo?
    /// 隐藏状态数据库同步串行链：快速来回切换时按序
    /// 落盘，旧值不覆盖新值。
    private var hiddenSyncTask: Task<Void, Never>?

    // MARK: 数据区
    @Published var remark: String = ""
    @Published private(set) var savedRemark: String = ""
    @Published private(set) var tweakFolder: String?
    @Published private(set) var tweakFolderNames: [String] = []

    // MARK: 容器区
    @Published private(set) var containers: [GuestContainerRecord] = []
    @Published private(set) var defaultFolderName: String?
    /// bookmark 无法解析的外部容器 folderName 集合。
    @Published private(set) var unresolvedFolders: Set<String> = []
    @Published var unusedContainers: [GuestContainerRecord] = []
    /// 待确认的非本地外部存储（原版警告弹窗）。
    @Published var pendingExternalURL: URL?

    // MARK: 启动区
    @Published private(set) var helperProcessesSupport = false
    @Published private(set) var isJITNeeded = false
    @Published private(set) var jitScriptLoaded = false
    @Published private(set) var is32bit = false
    @Published private(set) var selected32BitEmulator: String = ""
    @Published private(set) var emulatorCandidates:
        [GuestEmulatorCandidate] = []

    // MARK: 锁定 / 隐藏 / 多任务 / 语言
    @Published private(set) var isLocked = false
    @Published private(set) var isHidden = false
    @Published private(set) var multitask: AppMultitaskPreference = .default
    @Published private(set) var selectedLanguage: String = ""
    @Published private(set) var supportedLanguages: [String] = []

    // MARK: 修复项
    @Published private(set) var fixFilePickerNew = false
    @Published private(set) var fixLocalNotification = false
    @Published private(set) var fixBackgroundTaskIdentifiers = false
    @Published private(set) var doUseLCBundleId = false

    // MARK: 旋转 / 隐藏宿主 / TweakLoader
    /// 0 关闭、1 横屏、2 竖屏（LCOrientationLock rawValue）。
    @Published private(set) var orientationLock: Int = 0
    @Published private(set) var hideLiveStore = false
    @Published private(set) var dontInjectTweakLoader = false
    @Published private(set) var dontLoadTweakLoader = false
    @Published private(set) var tweakLoaderInjectFailed = false

    // MARK: 兼容 / SDK / 旧修复 / 状态栏 / 签名
    @Published private(set) var classicMode = false
    @Published private(set) var spoofSDKVersion = false
    @Published private(set) var doSymlinkInbox = false
    @Published private(set) var statusBarFix = false
    @Published private(set) var dontSign = false

    // MARK: 统计
    @Published private(set) var lastLaunched: Date?
    @Published private(set) var installationDate: Date?

    // MARK: 反馈 / 错误 / 进行中
    @Published var feedback: String?
    @Published var actionError: String?
    @Published private(set) var isWorking = false
    /// LCAppInfo 无法打开 bundle 时的就近警告；此时全部
    /// 写操作都会如实失败，不静默吞掉。
    @Published private(set) var loadWarning: String?

    init(
        app: GuestAppRecord,
        containerService: (any ContainerService)?,
        runtimeService: (any RuntimeService)?,
        database: DatabaseStack? = nil,
        paths: RuntimePaths = .standard
    ) {
        self.app = app
        self.containerService = containerService
        self.runtimeService = runtimeService
        self.database = database
        self.paths = paths
        self.appInfo = LCAppInfo(bundlePath: app.bundlePath.path)
        self.appInfo?.isShared = app.isShared
        self.appInfo?.relativeBundlePath = app.relativeBundlePath
        if appInfo == nil {
            loadWarning = String(
                localized: "The app bundle could not be opened, so changes cannot be saved."
            )
            UnifiedLogger.shared.error(
                presentedMessage: loadWarning ?? "",
                context: "guest settings LCAppInfo open failed (\(app.id))",
                category: .runtime
            )
        }
        loadFromDisk()
    }

    var displayName: String { app.displayName ?? app.id }
    var isShared: Bool { app.isShared }
    var canAddContainer: Bool { containers.count < Self.containerLimit }

    // MARK: - 读取

    /// 从 LCAppInfo.plist 重读全部字段（GuestAppRecord 已
    /// 解析字段以 plist 现值为准，避免记录过期）。
    func loadFromDisk() {
        let plist = appInfoPlist()
        remark = plist["remark"] as? String ?? app.remark ?? ""
        savedRemark = remark
        tweakFolder = plist["LCTweakFolder"] as? String ?? app.tweakFolder
        tweakFolderNames = scanTweakFolderNames()
        helperProcessesSupport = plist["helperProcessesSupport"] as? Bool ?? false
        isJITNeeded = plist["isJITNeeded"] as? Bool ?? app.isJITNeeded
        jitScriptLoaded = !(plist["jitLaunchScriptJs"] as? String ?? "").isEmpty
        is32bit = plist["is32bit"] as? Bool ?? false
        selected32BitEmulator = plist["selected32BitEmulator"] as? String ?? ""
        emulatorCandidates = scanEmulatorCandidates()
        isLocked = plist["isLocked"] as? Bool ?? app.isLocked
        isHidden = plist["isHidden"] as? Bool ?? app.isHidden
        multitask = AppMultitaskPreference(
            rawValue: plist["MultitaskSpecified"] as? Int ?? 0
        ) ?? .default
        selectedLanguage = plist["LCSelectedLanguage"] as? String ?? ""
        supportedLanguages = scanSupportedLanguages()
        fixFilePickerNew = plist["fixFilePickerNew"] as? Bool ?? false
        fixLocalNotification = plist["fixLocalNotification"] as? Bool ?? false
        fixBackgroundTaskIdentifiers =
            plist["fixBackgroundTaskIdentifiers"] as? Bool ?? false
        doUseLCBundleId = plist["doUseLCBundleId"] as? Bool ?? app.doUseLCBundleId
        orientationLock = plist["LCOrientationLock"] as? Int ?? 0
        hideLiveStore = plist["hideLiveStore"] as? Bool ?? false
        dontInjectTweakLoader = plist["dontInjectTweakLoader"] as? Bool ?? false
        dontLoadTweakLoader = plist["dontLoadTweakLoader"] as? Bool ?? false
        tweakLoaderInjectFailed =
            plist["LCTweakLoaderCantInject"] as? Bool ?? false
        classicMode = plist["classicMode"] as? Bool ?? app.classicMode
        spoofSDKVersion = (plist["spoofSDKVersion"] as? NSNumber)?
            .uint32Value != 0 && plist["spoofSDKVersion"] != nil
        doSymlinkInbox = plist["doSymlinkInbox"] as? Bool ?? false
        statusBarFix = plist["statusBarFix"] as? Bool ?? false
        dontSign = plist["dontSign"] as? Bool ?? app.dontSign
        lastLaunched = plist["lastLaunched"] as? Date ?? app.lastLaunched
        installationDate = plist["installationDate"] as? Date
            ?? app.installationDate
        reloadContainers()
    }

    private func appInfoPlist() -> [String: Any] {
        NSDictionary(
            contentsOf: app.bundlePath.appendingPathComponent("LCAppInfo.plist")
        ) as? [String: Any] ?? [:]
    }

    private func scanTweakFolderNames() -> [String] {
        let root = app.isShared ? paths.lcGroupTweakPath : paths.tweakPath
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return entries
            .filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?
                    .isDirectory == true
            }
            .map(\.lastPathComponent)
            .sorted()
    }

    private func scanEmulatorCandidates() -> [GuestEmulatorCandidate] {
        GuestAppRecord.scanAll(paths: paths)
            .filter { record in
                let info = NSDictionary(contentsOf: record.bundlePath
                    .appendingPathComponent("Info.plist")) as? [String: Any]
                return info?["LC32BitTranslationLayer"] as? Bool == true
            }
            .map {
                GuestEmulatorCandidate(
                    name: $0.displayName ?? $0.relativeBundlePath,
                    bundlePath: $0.relativeBundlePath
                )
            }
            .sorted { $0.name < $1.name }
    }

    private func scanSupportedLanguages() -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: app.bundlePath, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return entries
            .filter { $0.pathExtension == "lproj" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { $0 != "Base" }
            .sorted()
    }

    // MARK: - 写入基础

    /// 经 LCAppInfo setter 写入；失败弹窗 + 记日志并返回
    /// false，调用方不更新已发布状态（开关自动回滚）。
    @discardableResult
    private func write(_ action: (LCAppInfo) -> Void) -> Bool {
        guard let appInfo else {
            failMessage(
                String(localized: "The app bundle could not be opened, so changes cannot be saved."),
                context: "guest settings write failed (\(app.id))"
            )
            objectWillChange.send()
            return false
        }
        action(appInfo)
        return true
    }

    private func saved(_ message: String? = nil) {
        feedback = message ?? String(localized: "Saved")
    }

    private func fail(_ error: Error, context: String) {
        UnifiedLogger.shared.error(error, context: context, category: .runtime)
        actionError = error.localizedDescription
        objectWillChange.send()
    }

    private func failMessage(_ message: String, context: String) {
        UnifiedLogger.shared.error(
            presentedMessage: message, context: context, category: .runtime
        )
        actionError = message
        objectWillChange.send()
    }

    // MARK: - 数据区写入

    func saveRemark() {
        let value = remark
        guard write({ $0.remark = value }) else { return }
        savedRemark = value
        saved()
    }

    func setTweakFolder(_ folder: String?) {
        guard write({ $0.tweakFolder = folder }) else { return }
        tweakFolder = folder
        saved()
    }

    // MARK: - 启动区写入

    func setHelperProcessesSupport(_ value: Bool) {
        guard write({ $0.helperProcessesSupport = value }) else { return }
        helperProcessesSupport = value
        saved()
    }

    func setJITNeeded(_ value: Bool) {
        guard write({ $0.isJITNeeded = value }) else { return }
        isJITNeeded = value
        saved()
    }

    /// 导入 JIT 脚本文件：内容 base64 存入 jitLaunchScriptJs
    ///（原版同款，文件名不保存）。
    func importJITScript(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else {
                failMessage(
                    String(localized: "The selected JIT script file is empty."),
                    context: "JIT script import failed (\(app.id))"
                )
                return
            }
            guard write({ $0.jitLaunchScriptJs = data.base64EncodedString() })
            else { return }
            jitScriptLoaded = true
            saved(String(localized: "JIT script loaded"))
        } catch {
            fail(error, context: "JIT script import failed (\(app.id))")
        }
    }

    func clearJITScript() {
        guard write({ $0.jitLaunchScriptJs = nil }) else { return }
        jitScriptLoaded = false
        saved(String(localized: "JIT script removed"))
    }

    func setSelected32BitEmulator(_ value: String) {
        guard write({ $0.selected32BitEmulator = value }) else { return }
        selected32BitEmulator = value
        saved()
    }

    // MARK: - 锁定 / 隐藏 / 多任务 / 语言写入

    /// 锁定直接生效；解锁先经设备主人验证（原版 setLocked
    /// 同款），取消 / 失败保持锁定并给可见反馈。
    func setLocked(_ value: Bool) async {
        if value {
            guard write({ $0.isLocked = true }) else { return }
            isLocked = true
            saved()
            return
        }
        let result = await LiveDeviceOwnerAuthenticator().authenticate(
            reason: String(localized: "Unlock this app")
        )
        switch result {
        case .authenticated:
            guard write({ $0.isLocked = false }) else { return }
            isLocked = false
            saved()
        case .cancelled:
            feedback = String(localized: "Authentication cancelled; the app stays locked.")
            objectWillChange.send()
        case .failed(let detail):
            failMessage(
                detail ?? String(localized: "Authentication failed; the app stays locked."),
                context: "guest unlock authentication failed (\(app.id))"
            )
        }
    }

    /// 隐藏 / 取消隐藏：plist 落盘后立即广播，首页就地
    /// 更新图标与计数（返回首页即已生效，不等切后台）；
    /// 数据库 isHidden 串行同步（首页 OR 合并口径，见
    /// `database` 说明），同步后广播重载兜底最终真相。
    /// 数据库同步失败如实弹窗 / 记日志，首页重载按
    /// OR 合并结果呈现，不假装已切换。
    func setHidden(_ value: Bool) {
        guard write({ $0.isHidden = value }) else { return }
        isHidden = value
        saved()
        let bundleID = app.id
        GuestAppHiddenChange.post(bundleID: bundleID, hidden: value)
        let previous = hiddenSyncTask
        let database = self.database
        hiddenSyncTask = Task { [weak self] in
            await previous?.value
            var syncError: Error?
            if let database {
                do {
                    _ = try await database.setAppHidden(
                        bundleID: bundleID, hidden: value
                    )
                } catch {
                    syncError = error
                }
            }
            if let syncError {
                // sheet 已关闭（self 已释放）时仍记日志，
                // 不静默吞掉同步失败。
                if let self {
                    self.fail(
                        syncError,
                        context: "guest hidden database sync failed (\(bundleID))"
                    )
                } else {
                    UnifiedLogger.shared.error(
                        syncError,
                        context: "guest hidden database sync failed (\(bundleID))",
                        category: .database
                    )
                }
            }
            InstalledAppsReload.notifyChanged()
        }
    }

    func setMultitask(_ value: AppMultitaskPreference) {
        let mapped: MultitaskSpecified
        switch value {
        case .default: mapped = MultitaskSpecified.default
        case .no: mapped = MultitaskSpecified.no
        case .yes: mapped = MultitaskSpecified.yes
        }
        guard write({ $0.multitaskSpecified = mapped }) else { return }
        multitask = value
        saved()
    }

    func setSelectedLanguage(_ value: String) {
        guard write({ $0.selectedLanguage = value }) else { return }
        selectedLanguage = value
        saved()
    }

    // MARK: - 修复项写入

    func setFixFilePickerNew(_ value: Bool) {
        guard write({ $0.fixFilePickerNew = value }) else { return }
        fixFilePickerNew = value
        saved()
    }

    func setFixLocalNotification(_ value: Bool) {
        guard write({ $0.fixLocalNotification = value }) else { return }
        fixLocalNotification = value
        saved()
    }

    func setFixBackgroundTaskIdentifiers(_ value: Bool) {
        guard write({ $0.fixBackgroundTaskIdentifiers = value }) else { return }
        fixBackgroundTaskIdentifiers = value
        saved()
    }

    func setDoUseLCBundleId(_ value: Bool) {
        guard write({ $0.doUseLCBundleId = value }) else { return }
        doUseLCBundleId = value
        saved()
    }

    // MARK: - 旋转 / 隐藏宿主 / TweakLoader 写入

    func setOrientationLock(_ value: Int) {
        let mapped: LCOrientationLock
        switch value {
        case 1: mapped = LCOrientationLock.Landscape
        case 2: mapped = LCOrientationLock.Portrait
        default: mapped = LCOrientationLock.Disabled
        }
        guard write({ $0.orientationLock = mapped }) else { return }
        orientationLock = value
        saved()
    }

    func setHideLiveStore(_ value: Bool) {
        guard write({ $0.hideLiveStore = value }) else { return }
        hideLiveStore = value
        saved()
    }

    func setDontInjectTweakLoader(_ value: Bool) {
        guard write({ $0.dontInjectTweakLoader = value }) else { return }
        dontInjectTweakLoader = value
        saved()
    }

    func setDontLoadTweakLoader(_ value: Bool) {
        guard write({ $0.dontLoadTweakLoader = value }) else { return }
        dontLoadTweakLoader = value
        saved()
    }

    // MARK: - 兼容 / SDK / 旧修复 / 状态栏 / 签名写入

    func setClassicMode(_ value: Bool) {
        guard write({ $0.classicMode = value }) else { return }
        classicMode = value
        saved()
    }

    func setSpoofSDKVersion(_ value: Bool) {
        guard write({ $0.spoofSDKVersion = value }) else { return }
        spoofSDKVersion = value
        saved()
    }

    func setDoSymlinkInbox(_ value: Bool) {
        guard write({ $0.doSymlinkInbox = value }) else { return }
        doSymlinkInbox = value
        saved()
    }

    func setStatusBarFix(_ value: Bool) {
        guard write({ $0.statusBarFix = value }) else { return }
        statusBarFix = value
        saved()
    }

    func setDontSign(_ value: Bool) {
        guard write({ $0.dontSign = value }) else { return }
        dontSign = value
        saved()
    }

    /// 强制重新签名（契约：runtimeService.forceResignGuest）。
    func forceResign() async {
        guard !isWorking else { return }
        guard let runtimeService else {
            failMessage(
                String(localized: "Re-signing is unavailable because the runtime service is not connected."),
                context: "force re-sign unavailable (\(app.id))"
            )
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await runtimeService.forceResignGuest(bundleID: app.id)
            saved(String(localized: "Re-signed"))
        } catch {
            fail(error, context: "force re-sign failed (\(app.id))")
        }
    }

    // MARK: - 容器列表

    /// 重读 LCContainers + LCDataUUID，逐个解析容器记录；
    /// 外部容器以 bookmark 解析出的 URL 为准，解析失败
    /// 记入 unresolvedFolders（子页只给解绑 / 移除）。
    func reloadContainers() {
        let plist = appInfoPlist()
        defaultFolderName = plist["LCDataUUID"] as? String
        let entries = plist["LCContainers"] as? [[String: Any]] ?? []
        var records: [GuestContainerRecord] = []
        var unresolved: Set<String> = []
        for entry in entries {
            guard let folderName = entry["folderName"] as? String,
                  !folderName.isEmpty else { continue }
            let name = entry["name"] as? String ?? folderName
            let bookmark = entry["bookmarkData"] as? Data
            var record = GuestContainerRecord.load(
                folderName: folderName, name: name, isShared: app.isShared,
                bookmarkData: bookmark, paths: paths
            )
            if let bookmark {
                if let resolved = resolveBookmark(bookmark) {
                    record.containerURL = resolved
                    // 外部容器自身 plist 的字段以解析路径重读。
                    record = loadContainerRecord(
                        folderName: folderName, name: name,
                        isShared: false, bookmarkData: bookmark,
                        containerURL: resolved
                    )
                } else {
                    unresolved.insert(folderName)
                }
            }
            records.append(record)
        }
        if records.isEmpty, let dataUUID = defaultFolderName,
           !dataUUID.isEmpty {
            // 旧格式仅 LCDataUUID（GuestAppRecord.load 同口径）。
            records.append(GuestContainerRecord.load(
                folderName: dataUUID, name: dataUUID,
                isShared: app.isShared, paths: paths
            ))
        }
        containers = records
        unresolvedFolders = unresolved
    }

    private func loadContainerRecord(
        folderName: String, name: String, isShared: Bool,
        bookmarkData: Data?, containerURL: URL
    ) -> GuestContainerRecord {
        let plist = NSDictionary(contentsOf: containerURL
            .appendingPathComponent("LCContainerInfo.plist"))
            as? [String: Any] ?? [:]
        return GuestContainerRecord(
            folderName: folderName,
            name: plist["name"] as? String ?? name,
            isShared: isShared,
            isolateAppGroup: plist["isolateAppGroup"] as? Bool ?? false,
            spoofIdentifierForVendor:
                plist["spoofIdentifierForVendor"] as? Bool ?? false,
            spoofedIdentifier: plist["spoofedIdentifierForVendor"] as? String,
            bookmarkData: bookmarkData,
            keychainGroupIdHint: plist["keychainGroupId"] as? Int ?? -1,
            appIdentifierHint: plist["appIdentifier"] as? String,
            containerURL: containerURL
        )
    }

    private func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        return try? URL(
            resolvingBookmarkData: data, options: [],
            relativeTo: nil, bookmarkDataIsStale: &stale
        )
    }

    func container(folderName: String) -> GuestContainerRecord? {
        containers.first { $0.folderName == folderName }
    }

    func isDefault(_ record: GuestContainerRecord) -> Bool {
        record.folderName == defaultFolderName
    }

    /// 当前 LCContainers 条目（写回时保留未知键与 bookmark）。
    private func containerEntries() -> [[String: Any]] {
        appInfoPlist()["LCContainers"] as? [[String: Any]] ?? []
    }

    /// 写回容器条目列表：直写 LCAppInfo.plist 后重建
    /// LCAppInfo 实例刷新其内存缓存，避免下一次 setter 的
    /// save 用旧 LCContainers 覆盖（containerInfo 属性的
    /// NSArray<NSDictionary*> 桥接类型与 [[String: Any]]
    /// 不保证隐式转换，故不走该 setter）。
    @discardableResult
    private func writeContainerEntries(_ entries: [[String: Any]]) -> Bool {
        var plist = appInfoPlist()
        plist["LCContainers"] = entries
        do {
            try writePlist(
                plist,
                to: app.bundlePath.appendingPathComponent("LCAppInfo.plist")
            )
        } catch {
            fail(error, context: "container entries write failed (\(app.id))")
            return false
        }
        refreshAppInfo()
        return true
    }

    /// 重建 LCAppInfo 使其缓存与刚落盘的 plist 一致。
    private func refreshAppInfo() {
        appInfo = LCAppInfo(bundlePath: app.bundlePath.path)
        appInfo?.isShared = app.isShared
        appInfo?.relativeBundlePath = app.relativeBundlePath
    }

    @discardableResult
    private func writeDefaultFolder(_ folderName: String?) -> Bool {
        write { $0.dataUUID = folderName }
    }

    private var dataRoot: URL {
        app.isShared ? paths.lcGroupDataPath : paths.dataPath
    }

    private func freeKeychainGroupId() -> Int {
        GuestContainerProvisioner.freeKeychainGroupId(
            dataRoots: [paths.dataPath, paths.lcGroupDataPath]
        )
    }

    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: dict, format: .binary, options: 0
        )
        try data.write(to: url, options: [.atomic])
    }

    /// 容器是否正被某个宿主占用（原版 saveContainer /
    /// 删除前同款判定）；占用时返回宿主 scheme。
    private func containerInUse(_ folderName: String) -> String? {
        LCSharedUtils.getContainerUsingLCScheme(withFolderName: folderName)
    }

    @discardableResult
    private func guardNotInUse(_ record: GuestContainerRecord) -> Bool {
        guard let scheme = containerInUse(record.folderName) else {
            return true
        }
        failMessage(
            String(
                format: String(localized: "This container is in use by %@."),
                scheme
            ),
            context: "container in use (\(record.folderName))"
        )
        return false
    }

    /// 在容器目录的 security-scoped 访问内执行（外部容器
    /// 需要，本地容器直接执行）。
    private func withContainerAccess<T>(
        _ record: GuestContainerRecord, _ body: (URL) throws -> T
    ) throws -> T {
        let url = record.containerURL
        let scoped = record.bookmarkData != nil
            && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    // MARK: - 新建 / 外部 / 未使用容器

    func createContainer(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            failMessage(
                String(localized: "Container name cannot be empty."),
                context: "create container failed (\(app.id))"
            )
            return
        }
        guard canAddContainer else {
            failMessage(
                String(localized: "Too many containers."),
                context: "create container failed (\(app.id))"
            )
            return
        }
        let folderName = UUID().uuidString
        let directory = dataRoot.appendingPathComponent(
            folderName, isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            try writePlist([
                "appIdentifier": app.id,
                "name": trimmed,
                "keychainGroupId": freeKeychainGroupId(),
                "isolateAppGroup": false,
                "spoofIdentifierForVendor": false,
            ], to: directory.appendingPathComponent("LCContainerInfo.plist"))
        } catch {
            fail(error, context: "create container failed (\(app.id))")
            return
        }
        appendContainerEntry(
            ["folderName": folderName, "name": trimmed],
            successMessage: String(
                format: String(localized: "Container \"%@\" created"),
                trimmed
            )
        )
    }

    /// 外部存储选择结果：非本地卷先警告确认（原版同款），
    /// 本地卷直接添加。
    func handleExternalSelection(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(
            forKeys: [.volumeIsLocalKey, .volumeIsInternalKey]
        )
        if values?.volumeIsLocal == true,
           values?.volumeIsInternal == true {
            addExternalContainer(url)
        } else {
            pendingExternalURL = url
        }
    }

    func confirmPendingExternal() {
        guard let url = pendingExternalURL else { return }
        pendingExternalURL = nil
        addExternalContainer(url)
    }

    func addExternalContainer(_ url: URL) {
        guard canAddContainer else {
            failMessage(
                String(localized: "Too many containers."),
                context: "add external container failed (\(app.id))"
            )
            return
        }
        let folderName = url.lastPathComponent
        guard !containers.contains(where: { $0.folderName == folderName })
        else {
            failMessage(
                String(localized: "A container with this folder name is already bound to this app."),
                context: "add external container failed (\(app.id))"
            )
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            _ = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil
            )
            // 原版 LCUtils.bookmark 同款 options（1<<11）。
            let bookmark = try url.bookmarkData(
                options: URL.BookmarkCreationOptions(rawValue: 1 << 11),
                includingResourceValuesForKeys: nil, relativeTo: nil
            )
            let plistURL = url.appendingPathComponent("LCContainerInfo.plist")
            let existing = NSDictionary(contentsOf: plistURL)
                as? [String: Any]
            let name = existing?["name"] as? String
                ?? existing?["folderName"] as? String
                ?? folderName
            if existing == nil {
                // 空文件夹：分配钥匙串组并写入容器标记 plist。
                try writePlist([
                    "appIdentifier": app.id,
                    "name": name,
                    "keychainGroupId": freeKeychainGroupId(),
                    "isolateAppGroup": false,
                    "spoofIdentifierForVendor": false,
                ], to: plistURL)
            }
            appendContainerEntry(
                ["folderName": folderName, "name": name,
                 "bookmarkData": bookmark],
                successMessage: String(
                    format: String(localized: "External container \"%@\" added"),
                    name
                )
            )
        } catch {
            fail(error, context: "add external container failed (\(app.id))")
        }
    }

    /// 未使用容器：私有数据根下带容器标记、且未绑定任何
    /// 客人应用的文件夹（原版 LCSelectContainerView 同款，
    /// 仅私有应用可用）。
    func loadUnusedContainers() {
        let bound = Set(
            GuestAppRecord.scanAll(paths: paths)
                .flatMap(\.containers)
                .map(\.folderName)
        )
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: paths.dataPath, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        unusedContainers = entries.compactMap { entry in
            let folderName = entry.lastPathComponent
            guard !bound.contains(folderName),
                  !containers.contains(where: { $0.folderName == folderName }),
                  FileManager.default.fileExists(atPath: entry
                      .appendingPathComponent("LCContainerInfo.plist").path)
            else { return nil }
            return loadContainerRecord(
                folderName: folderName, name: folderName, isShared: false,
                bookmarkData: nil, containerURL: entry
            )
        }
        .sorted { $0.name < $1.name }
    }

    func addUnusedContainers(folderNames: Set<String>) {
        guard !folderNames.isEmpty else { return }
        guard containers.count + folderNames.count <= Self.containerLimit
        else {
            failMessage(
                String(localized: "Too many containers."),
                context: "add unused container failed (\(app.id))"
            )
            return
        }
        var entries = containerEntries()
        for folderName in folderNames.sorted() {
            guard let record = unusedContainers.first(
                where: { $0.folderName == folderName }
            ) else { continue }
            // 旧容器钥匙串组为 -1 / 缺失时补分配（原版同款），
            // 并把 appIdentifier 提示更新为本应用。
            let plistURL = record.containerURL
                .appendingPathComponent("LCContainerInfo.plist")
            if var plist = NSDictionary(contentsOf: plistURL)
                as? [String: Any] {
                let groupId = plist["keychainGroupId"] as? Int ?? -1
                if !(0..<Self.containerLimit).contains(groupId) {
                    plist["keychainGroupId"] = freeKeychainGroupId()
                }
                plist["appIdentifier"] = app.id
                do {
                    try writePlist(plist, to: plistURL)
                } catch {
                    fail(error, context: "add unused container failed (\(folderName))")
                    return
                }
            }
            entries.append(["folderName": folderName, "name": record.name])
        }
        let wasEmpty = containers.isEmpty
        guard writeContainerEntries(entries) else { return }
        if wasEmpty, let first = entries.first?["folderName"] as? String {
            _ = writeDefaultFolder(first)
        }
        reloadContainers()
        loadUnusedContainers()
        saved(String(localized: "Containers added"))
    }

    private func appendContainerEntry(
        _ entry: [String: Any], successMessage: String
    ) {
        var entries = containerEntries()
        let wasEmpty = entries.isEmpty && containers.isEmpty
        entries.append(entry)
        guard writeContainerEntries(entries) else { return }
        if wasEmpty, let folderName = entry["folderName"] as? String {
            _ = writeDefaultFolder(folderName)
        }
        reloadContainers()
        saved(successMessage)
    }

    // MARK: - 容器子页操作

    func renameContainer(_ record: GuestContainerRecord, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            failMessage(
                String(localized: "Container name cannot be empty."),
                context: "rename container failed (\(record.folderName))"
            )
            return
        }
        guard guardNotInUse(record) else { return }
        var entries = containerEntries()
        for index in entries.indices
        where entries[index]["folderName"] as? String == record.folderName {
            entries[index]["name"] = trimmed
        }
        guard writeContainerEntries(entries) else { return }
        updateContainerPlist(record, fields: ["name": trimmed])
        reloadContainers()
        saved()
    }

    func setContainerIsolateAppGroup(
        _ record: GuestContainerRecord, value: Bool
    ) {
        guard guardNotInUse(record) else {
            objectWillChange.send()
            return
        }
        if updateContainerPlist(record, fields: ["isolateAppGroup": value]) {
            reloadContainers()
            saved()
        } else {
            objectWillChange.send()
        }
    }

    /// 伪造 IDFV 开关：开启且尚无 UUID 时自动生成一个
    ///（原版空值不生效，这里生成后字段可见、可改）。
    func setContainerSpoofIDFV(
        _ record: GuestContainerRecord, value: Bool
    ) {
        guard guardNotInUse(record) else {
            objectWillChange.send()
            return
        }
        var fields: [String: Any] = ["spoofIdentifierForVendor": value]
        if value, (record.spoofedIdentifier ?? "").isEmpty {
            fields["spoofedIdentifierForVendor"] = UUID().uuidString
        }
        if updateContainerPlist(record, fields: fields) {
            reloadContainers()
            saved()
        } else {
            objectWillChange.send()
        }
    }

    func saveContainerIDFV(_ record: GuestContainerRecord, text: String) {
        guard let uuid = UUID(uuidString: text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )) else {
            failMessage(
                String(localized: "Invalid UUID."),
                context: "spoofed IDFV save failed (\(record.folderName))"
            )
            return
        }
        guard guardNotInUse(record) else { return }
        if updateContainerPlist(record, fields: [
            "spoofIdentifierForVendor": true,
            "spoofedIdentifierForVendor": uuid.uuidString,
        ]) {
            reloadContainers()
            saved()
        }
    }

    /// 写容器 LCContainerInfo.plist 指定字段，保留其余键。
    @discardableResult
    private func updateContainerPlist(
        _ record: GuestContainerRecord, fields: [String: Any]
    ) -> Bool {
        do {
            try withContainerAccess(record) { url in
                let plistURL = url.appendingPathComponent(
                    "LCContainerInfo.plist"
                )
                var plist = NSDictionary(contentsOf: plistURL)
                    as? [String: Any] ?? [:]
                for (key, value) in fields { plist[key] = value }
                try writePlist(plist, to: plistURL)
            }
            return true
        } catch {
            fail(error, context: "container info write failed (\(record.folderName))")
            return false
        }
    }

    /// 设为默认容器：LCDataUUID 指向它，并移到 LCContainers
    /// 首位（LiveStore 启动取首个容器，两处保持一致）。
    func setDefaultContainer(_ record: GuestContainerRecord) {
        var entries = containerEntries()
        guard let index = entries.firstIndex(where: {
            $0["folderName"] as? String == record.folderName
        }) else {
            // 旧格式合成容器不在条目列表里：先物化条目。
            entries.insert(
                ["folderName": record.folderName, "name": record.name],
                at: 0
            )
            guard writeContainerEntries(entries) else { return }
            guard writeDefaultFolder(record.folderName) else { return }
            reloadContainers()
            saved(String(localized: "Default container updated"))
            return
        }
        let entry = entries.remove(at: index)
        entries.insert(entry, at: 0)
        guard writeContainerEntries(entries) else { return }
        guard writeDefaultFolder(record.folderName) else { return }
        reloadContainers()
        saved(String(localized: "Default container updated"))
    }

    /// 打开数据文件夹（Files）：私有 / 外部容器可达；
    /// 共享容器在 App Group 内，Files 无法直达，如实报错。
    func openDataFolder(_ record: GuestContainerRecord) {
        if record.isShared, record.bookmarkData == nil {
            failMessage(
                String(localized: "Shared container data folders cannot be opened in Files."),
                context: "open data folder failed (\(record.folderName))"
            )
            return
        }
        guard let url = URL(
            string: "shareddocuments://\(record.containerURL.path)"
        ) else {
            failMessage(
                String(localized: "Could not build the data folder URL."),
                context: "open data folder failed (\(record.folderName))"
            )
            return
        }
        Task {
            let opened = await UIApplication.shared.open(url)
            if opened {
                saved(String(localized: "Opening data folder in Files"))
            } else {
                failMessage(
                    String(localized: "Files could not open the data folder."),
                    context: "open data folder failed (\(record.folderName))"
                )
            }
        }
    }

    /// 解绑：只从本应用容器列表移除，数据保留在原地。
    func unbindContainer(_ record: GuestContainerRecord) -> Bool {
        guard guardNotInUse(record) else { return false }
        let entries = containerEntries().filter {
            $0["folderName"] as? String != record.folderName
        }
        guard writeContainerEntries(entries) else { return false }
        if defaultFolderName == record.folderName {
            _ = writeDefaultFolder(
                entries.first?["folderName"] as? String
            )
        }
        reloadContainers()
        saved(String(localized: "Container unbound; its data was kept"))
        return true
    }

    /// 删数据：清空容器目录内容，保留容器标记 plist。
    func deleteContainerData(_ record: GuestContainerRecord) {
        guard guardNotInUse(record) else { return }
        do {
            try withContainerAccess(record) { url in
                let contents = try FileManager.default
                    .contentsOfDirectory(
                        at: url, includingPropertiesForKeys: nil
                    )
                for item in contents
                where item.lastPathComponent != "LCContainerInfo.plist" {
                    try FileManager.default.removeItem(at: item)
                }
            }
            saved(String(localized: "Container data deleted"))
        } catch {
            fail(error, context: "delete container data failed (\(record.folderName))")
        }
    }

    /// 清钥匙串：按原版 removeAppKeychain 口径，删 alis
    /// 等于容器 folderName 的全部类别条目。
    func clearContainerKeychain(_ record: GuestContainerRecord) {
        guard guardNotInUse(record) else { return }
        let classes: [CFString] = [
            kSecClassGenericPassword, kSecClassInternetPassword,
            kSecClassCertificate, kSecClassKey, kSecClassIdentity,
        ]
        var failures: [OSStatus] = []
        for secClass in classes {
            let query: [String: Any] = [
                kSecClass as String: secClass,
                "alis": record.folderName,
            ]
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess, status != errSecItemNotFound {
                failures.append(status)
            }
        }
        if failures.isEmpty {
            saved(String(localized: "Keychain items cleared"))
        } else {
            failMessage(
                String(
                    format: String(
                        localized: "Failed to clear some keychain items (status %@)."
                    ),
                    failures.map { String($0) }.joined(separator: ", ")
                ),
                context: "clear keychain failed (\(record.folderName))"
            )
        }
    }

    /// 删容器：删除本地容器文件夹并解绑。外部容器不在
    /// 本页删外部数据，只解绑（原版同款：bookmark 容器
    /// 不显示删容器）。
    func deleteContainer(_ record: GuestContainerRecord) -> Bool {
        guard record.bookmarkData == nil else {
            return unbindContainer(record)
        }
        guard guardNotInUse(record) else { return false }
        do {
            try FileManager.default.removeItem(at: record.containerURL)
        } catch {
            fail(error, context: "delete container failed (\(record.folderName))")
            return false
        }
        let entries = containerEntries().filter {
            $0["folderName"] as? String != record.folderName
        }
        guard writeContainerEntries(entries) else { return false }
        if defaultFolderName == record.folderName {
            _ = writeDefaultFolder(
                entries.first?["folderName"] as? String
            )
        }
        reloadContainers()
        saved(String(localized: "Container deleted"))
        return true
    }

    // MARK: - 客人偏好（Settings.bundle）

    /// bundle 内 Settings.bundle/Root.plist 是否存在。
    var settingsBundleURL: URL? {
        let url = app.bundlePath.appendingPathComponent(
            "Settings.bundle", isDirectory: true
        )
        let root = url.appendingPathComponent("Root.plist")
        return FileManager.default.fileExists(atPath: root.path) ? url : nil
    }
}

// MARK: - 客人偏好存储

/// Settings.bundle 偏好页的读写：值存容器
/// `Library/Preferences/<suite>.plist`（suite 取
/// ApplicationGroupContainerIdentifier，缺省为客人
/// Bundle ID，与原版 AppPreferenceModel 同口径）。
@MainActor
final class GuestPreferencesStore: ObservableObject {
    let settingsBundle: Bundle
    private let containerURL: URL
    private let bundleID: String
    @Published var feedback: String?
    @Published var actionError: String?
    private var values: [String: Any] = [:]
    private var loadedSuite: String?

    init(settingsBundleURL: URL, containerURL: URL, bundleID: String) {
        self.settingsBundle = Bundle(url: settingsBundleURL)
            ?? Bundle.main
        self.containerURL = containerURL
        self.bundleID = bundleID
    }

    /// 偏好 plist URL（suite 决定文件名）。
    private func preferencesURL(suite: String) -> URL {
        containerURL
            .appendingPathComponent("Library/Preferences", isDirectory: true)
            .appendingPathComponent("\(suite).plist")
    }

    /// 载入指定 suite 的现值（页面出现时调用）。
    func load(suite: String?) {
        let suiteName = suite ?? bundleID
        loadedSuite = suiteName
        values = NSDictionary(contentsOf: preferencesURL(suite: suiteName))
            as? [String: Any] ?? [:]
        objectWillChange.send()
    }

    func value(forKey key: String) -> Any? { values[key] }

    func setValue(_ value: Any?, forKey key: String) {
        guard let suiteName = loadedSuite else { return }
        if let value {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
        do {
            let directory = preferencesURL(suite: suiteName)
                .deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            let data = try PropertyListSerialization.data(
                fromPropertyList: values, format: .binary, options: 0
            )
            try data.write(
                to: preferencesURL(suite: suiteName), options: [.atomic]
            )
            feedback = String(localized: "Saved")
        } catch {
            UnifiedLogger.shared.error(
                error, context: "guest preferences write failed (\(key))",
                category: .runtime
            )
            actionError = error.localizedDescription
        }
    }

    /// Settings.bundle 内的标题本地化（StringsTable），
    /// 缺失时回退 en.lproj，再缺失原样返回。
    func localize(_ key: String, table: String?) -> String {
        guard let table else { return key }
        let message = settingsBundle.localizedString(
            forKey: key, value: nil, table: table
        )
        if message != key { return message }
        if let enPath = settingsBundle.path(
            forResource: "en", ofType: "lproj"
        ), let enBundle = Bundle(path: enPath) {
            return enBundle.localizedString(
                forKey: key, value: nil, table: table
            )
        }
        return key
    }
}

/// plist 值相等判定（NSNumber / NSString 等桥接类型）。
func guestPlistValuesEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case let (left?, right?):
        if let leftObject = left as? NSObject,
           let rightObject = right as? NSObject {
            return leftObject.isEqual(rightObject)
        }
        return String(describing: left) == String(describing: right)
    default: return false
    }
}
