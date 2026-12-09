// GuestAppRecord.swift — LiveStore Phase 3 Wave 1
//
// Filesystem-backed guest app / container records. Read-only parsing of
// the base on-disk formats (`LCAppInfo.plist` + `LCContainerInfo.plist`,
// see base `LCAppInfo.m` / `LCContainer.swift`); no ObjC dependency, no
// migration of legacy formats (D-12), no signing (Phase 2 owns that).
//
// Key facts mirrored from the base:
// - `LCAppInfo.plist` keys: `LCDataUUID`, `LCContainers`, `LCBundleIdentifier`,
//   `LCOrignalBundleIdentifier` (base spelling, typo included), `isJITNeeded`,
//   `isHidden`, `isLocked`, `classicMode`, `doUseLCBundleId`, `dontSign`,
//   `LCTweakFolder`, `jitLaunchScriptJs`, `lastLaunched`, `installationDate`,
//   `remark`, `LCSelectedLanguage`, `LCOrientationLock`,
//   `hideLiveStore`, `dontInjectTweakLoader`,
//   `dontLoadTweakLoader`, `doSymlinkInbox`, `fixFilePickerNew`,
//   `fixLocalNotification`, `fixBackgroundTaskIdentifiers`,
//   `helperProcessesSupport`, `statusBarFix`, `spoofSDKVersion`,
//   `is32bit`, `selected32BitEmulator`.
// - `LCContainers` entries: `folderName`, `name`, optional `bookmarkData`.
// - Legacy upgrade (base `LCAppInfo.containers` getter): an app with
//   `LCDataUUID` and no `LCContainers` gets one synthesized container from
//   the UUID. The new app synthesizes it in memory only; it never writes
//   a `keychainGroupId: 0` plist back (S5: the plist value is a hint, the
//   `KeychainGroupRegistry` is authoritative).
// - `LCContainerInfo.plist` keys: `appIdentifier`, `name`, `keychainGroupId`,
//   `isolateAppGroup`, `spoofIdentifierForVendor`, `spoofedIdentifierForVendor`.
//   `keychainGroupId` / `appIdentifier` read here are HINTS ONLY (S5).

import Foundation

/// 应用级多任务偏好（base `MultitaskSpecified`，`LCAppInfo.plist` 的
/// `MultitaskSpecified` 键：0 跟随全局，1 不进舞台，2 进舞台）。
public enum AppMultitaskPreference: Int, Sendable, Equatable {
    case `default` = 0
    case no = 1
    case yes = 2
}

/// A guest container record (one data-isolation unit).
public struct GuestContainerRecord: Sendable, Equatable {
    /// Folder name under `Data/Application/` (the container identifier).
    public var folderName: String
    /// Display name.
    public var name: String
    /// Shared container (lives under the App Group) or private.
    public var isShared: Bool
    /// Isolate the container's App Group.
    public var isolateAppGroup: Bool
    /// Spoof identifierForVendor inside the container.
    public var spoofIdentifierForVendor: Bool
    /// Spoofed identifier, when spoofing is on.
    public var spoofedIdentifier: String?
    /// Security-scoped bookmark, when the app's `LCContainers` entry has one.
    public var bookmarkData: Data?
    /// `keychainGroupId` from `LCContainerInfo.plist`. HINT ONLY — the
    /// `KeychainGroupRegistry` is authoritative (S5).
    public var keychainGroupIdHint: Int
    /// `appIdentifier` from `LCContainerInfo.plist`. HINT ONLY (S5).
    public var appIdentifierHint: String?
    /// Container folder on disk.
    public var containerURL: URL

    public init(
        folderName: String,
        name: String,
        isShared: Bool,
        isolateAppGroup: Bool = false,
        spoofIdentifierForVendor: Bool = false,
        spoofedIdentifier: String? = nil,
        bookmarkData: Data? = nil,
        keychainGroupIdHint: Int = -1,
        appIdentifierHint: String? = nil,
        containerURL: URL
    ) {
        self.folderName = folderName
        self.name = name
        self.isShared = isShared
        self.isolateAppGroup = isolateAppGroup
        self.spoofIdentifierForVendor = spoofIdentifierForVendor
        self.spoofedIdentifier = spoofedIdentifier
        self.bookmarkData = bookmarkData
        self.keychainGroupIdHint = keychainGroupIdHint
        self.appIdentifierHint = appIdentifierHint
        self.containerURL = containerURL
    }

    /// `LCContainerInfo.plist` entry as stored in the app's `LCContainers`.
    public func toDict() -> [String: Any] {
        var dict: [String: Any] = ["folderName": folderName, "name": name]
        if let bookmarkData {
            dict["bookmarkData"] = bookmarkData
        }
        return dict
    }

    /// Load one container record. Reads `LCContainerInfo.plist` when present;
    /// missing plist means defaults (name = folderName, group hint -1).
    public static func load(
        folderName: String,
        name: String,
        isShared: Bool,
        bookmarkData: Data? = nil,
        paths: RuntimePaths
    ) -> GuestContainerRecord {
        let base = isShared ? paths.lcGroupDataPath : paths.dataPath
        let containerURL = base.appendingPathComponent(folderName, isDirectory: true)
        let plistURL = containerURL.appendingPathComponent("LCContainerInfo.plist")
        var isolateAppGroup = false
        var spoofIdentifierForVendor = false
        var spoofedIdentifier: String?
        var keychainGroupIdHint = -1
        var appIdentifierHint: String?
        if let plist = NSDictionary(contentsOf: plistURL) as? [String: Any] {
            isolateAppGroup = plist["isolateAppGroup"] as? Bool ?? false
            spoofIdentifierForVendor = plist["spoofIdentifierForVendor"] as? Bool ?? false
            spoofedIdentifier = plist["spoofedIdentifierForVendor"] as? String
            keychainGroupIdHint = plist["keychainGroupId"] as? Int ?? -1
            appIdentifierHint = plist["appIdentifier"] as? String
        }
        return GuestContainerRecord(
            folderName: folderName,
            name: name,
            isShared: isShared,
            isolateAppGroup: isolateAppGroup,
            spoofIdentifierForVendor: spoofIdentifierForVendor,
            spoofedIdentifier: spoofedIdentifier,
            bookmarkData: bookmarkData,
            keychainGroupIdHint: keychainGroupIdHint,
            appIdentifierHint: appIdentifierHint,
            containerURL: containerURL
        )
    }
}

/// 经典启动模式缓存（base `LCAppInfo.LCClassicModeCache`：`defaultClassicMode`
/// 与写缓存时的 iOS 主版本号）。只读；写缓存与 SpringBoard 探测
///（`LCGetDefaultClassicMode`）不在 Wave L 范围。
public struct ClassicModeCache: Sendable, Equatable {
    /// 缓存的经典模式值。
    public var mode: Int
    /// 写缓存时的 iOS 主版本号。
    public var systemMajorVersion: Int

    public init(mode: Int, systemMajorVersion: Int) {
        self.mode = mode
        self.systemMajorVersion = systemMajorVersion
    }
}

/// A guest app record (one installed `.app` bundle + its containers).
public struct GuestAppRecord: Sendable, Equatable, Identifiable {
    /// Bundle ID.
    public var id: String
    /// Bundle folder on disk.
    public var bundlePath: URL
    /// Shared bundle (lives under the App Group) or private.
    public var isShared: Bool
    /// Display name.
    public var displayName: String?
    /// Short version string.
    public var version: String?
    /// Original Bundle ID before LiveContainer patching, if any.
    public var originalBundleIdentifier: String?
    /// JIT is required to run this app.
    public var isJITNeeded: Bool
    /// Hidden from the app list.
    public var isHidden: Bool
    /// Locked (needs authentication to run).
    public var isLocked: Bool
    /// Classic single-task launch mode.
    public var classicMode: Bool
    /// Cached classic mode (`LCClassicModeCache` in `LCAppInfo.plist`),
    /// if the guest was ever launched in classic mode.
    public var classicModeCache: ClassicModeCache?
    /// Per-app multitask preference (`MultitaskSpecified`).
    public var multitaskSpecified: AppMultitaskPreference
    /// Use the LiveContainer Bundle ID instead of the original.
    public var doUseLCBundleId: Bool
    /// Skip signing on launch.
    public var dontSign: Bool
    /// Tweak folder name, if any.
    public var tweakFolder: String?
    /// Legacy data UUID (pre-container identifier).
    public var dataUUID: String?
    /// Containers this app belongs to.
    public var containers: [GuestContainerRecord]
    /// JavaScript run after JIT is enabled, if any.
    public var jitLaunchScriptJs: String?
    /// URL schemes the guest handles (`CFBundleURLTypes` in
    /// `Info.plist`; base `LCAppInfo.urlSchemes`). Used by the JIT LC
    /// flow (L3) to find the StikDebug / StosDebug tool guest.
    public var urlSchemes: [String]
    /// Last launch date.
    public var lastLaunched: Date?
    /// Installation date.
    public var installationDate: Date?
    /// User remark.
    public var remark: String?
    /// `LCSelectedLanguage`; nil = follow system (empty string in the plist also reads as nil, base setter semantics).
    public var selectedLanguage: String?
    /// `LCOrientationLock` raw value; 0 = none.
    public var orientationLock: Int
    /// `hideLiveStore`.
    public var hideLiveStore: Bool
    /// `dontInjectTweakLoader`.
    public var dontInjectTweakLoader: Bool
    /// `dontLoadTweakLoader`.
    public var dontLoadTweakLoader: Bool
    /// `doSymlinkInbox`.
    public var doSymlinkInbox: Bool
    /// `fixFilePickerNew`.
    public var fixFilePickerNew: Bool
    /// `fixLocalNotification`.
    public var fixLocalNotification: Bool
    /// `fixBackgroundTaskIdentifiers`.
    public var fixBackgroundTaskIdentifiers: Bool
    /// `helperProcessesSupport`.
    public var helperProcessesSupport: Bool
    /// `statusBarFix`.
    public var statusBarFix: Bool
    /// `spoofSDKVersion`.
    public var spoofSDKVersion: Bool
    /// `is32bit`.
    public var is32bit: Bool
    /// `selected32BitEmulator`; nil = none selected.
    public var selected32BitEmulator: String?

    public init(
        id: String,
        bundlePath: URL,
        isShared: Bool,
        displayName: String? = nil,
        version: String? = nil,
        originalBundleIdentifier: String? = nil,
        isJITNeeded: Bool = false,
        isHidden: Bool = false,
        isLocked: Bool = false,
        classicMode: Bool = false,
        classicModeCache: ClassicModeCache? = nil,
        multitaskSpecified: AppMultitaskPreference = .default,
        doUseLCBundleId: Bool = false,
        dontSign: Bool = false,
        tweakFolder: String? = nil,
        dataUUID: String? = nil,
        containers: [GuestContainerRecord] = [],
        jitLaunchScriptJs: String? = nil,
        urlSchemes: [String] = [],
        lastLaunched: Date? = nil,
        installationDate: Date? = nil,
        remark: String? = nil,
        selectedLanguage: String? = nil,
        orientationLock: Int = 0,
        hideLiveStore: Bool = false,
        dontInjectTweakLoader: Bool = false,
        dontLoadTweakLoader: Bool = false,
        doSymlinkInbox: Bool = false,
        fixFilePickerNew: Bool = false,
        fixLocalNotification: Bool = false,
        fixBackgroundTaskIdentifiers: Bool = false,
        helperProcessesSupport: Bool = false,
        statusBarFix: Bool = false,
        spoofSDKVersion: Bool = false,
        is32bit: Bool = false,
        selected32BitEmulator: String? = nil
    ) {
        self.id = id
        self.bundlePath = bundlePath
        self.isShared = isShared
        self.displayName = displayName
        self.version = version
        self.originalBundleIdentifier = originalBundleIdentifier
        self.isJITNeeded = isJITNeeded
        self.isHidden = isHidden
        self.isLocked = isLocked
        self.classicMode = classicMode
        self.classicModeCache = classicModeCache
        self.multitaskSpecified = multitaskSpecified
        self.doUseLCBundleId = doUseLCBundleId
        self.dontSign = dontSign
        self.tweakFolder = tweakFolder
        self.dataUUID = dataUUID
        self.containers = containers
        self.jitLaunchScriptJs = jitLaunchScriptJs
        self.urlSchemes = urlSchemes
        self.lastLaunched = lastLaunched
        self.installationDate = installationDate
        self.remark = remark
        self.selectedLanguage = selectedLanguage
        self.orientationLock = orientationLock
        self.hideLiveStore = hideLiveStore
        self.dontInjectTweakLoader = dontInjectTweakLoader
        self.dontLoadTweakLoader = dontLoadTweakLoader
        self.doSymlinkInbox = doSymlinkInbox
        self.fixFilePickerNew = fixFilePickerNew
        self.fixLocalNotification = fixLocalNotification
        self.fixBackgroundTaskIdentifiers = fixBackgroundTaskIdentifiers
        self.helperProcessesSupport = helperProcessesSupport
        self.statusBarFix = statusBarFix
        self.spoofSDKVersion = spoofSDKVersion
        self.is32bit = is32bit
        self.selected32BitEmulator = selected32BitEmulator
    }

    /// Path of this bundle relative to its Applications root
    /// (e.g. `Guest.app`). This is what the base writes as the `selected`
    /// UserDefaults key on launch (`LCAppModel.runApp`).
    public var relativeBundlePath: String {
        bundlePath.lastPathComponent
    }

    /// The container launch uses: the first `LCContainers` entry.
    /// Nil only for a bundle with no container at all (imported
    /// before P8-016 provisioning); launch provisions a default
    /// container for those instead of failing.
    public var currentContainer: GuestContainerRecord? {
        containers.first
    }

    /// Classic launch mode for `LCSharedUtils.launchToGuestAppWithClassicMode`
    /// (base `LCAppInfo.defaultClassicMode`): 0 unless the app is
    /// classic-only, then the cached `LCClassicModeCache.defaultClassicMode`
    /// from `LCAppInfo.plist` (valid only when written for the current iOS
    /// major version). No valid cache → 0, the same fallback base's
    /// URL-launch path uses; the SpringBoard probe
    /// (`LCGetDefaultClassicMode`) is not vendored in Wave L.
    public var defaultClassicMode: UInt {
        guard classicMode,
              let cache = classicModeCache,
              cache.systemMajorVersion == ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        else { return 0 }
        return UInt(max(0, cache.mode))
    }

    /// Load a guest record from a bundle folder. Returns nil when the folder
    /// is not a readable guest bundle (no `Info.plist`).
    public static func load(bundlePath: URL, isShared: Bool, paths: RuntimePaths) -> GuestAppRecord? {
        guard let infoPlist = NSDictionary(contentsOf: bundlePath.appendingPathComponent("Info.plist")) as? [String: Any] else {
            return nil
        }
        let appInfo = NSDictionary(contentsOf: bundlePath.appendingPathComponent("LCAppInfo.plist")) as? [String: Any] ?? [:]
        let bundleID = appInfo["LCBundleIdentifier"] as? String
            ?? infoPlist["CFBundleIdentifier"] as? String
            ?? bundlePath.deletingPathExtension().lastPathComponent
        let displayName = infoPlist["CFBundleDisplayName"] as? String
            ?? infoPlist["CFBundleName"] as? String
        let dataUUID = appInfo["LCDataUUID"] as? String
        let containerDicts = appInfo["LCContainers"] as? [[String: Any]]
        var containers: [GuestContainerRecord] = []
        for dict in containerDicts ?? [] {
            guard let folderName = dict["folderName"] as? String,
                  !folderName.isEmpty else { continue }
            containers.append(GuestContainerRecord.load(
                folderName: folderName,
                name: dict["name"] as? String ?? folderName,
                isShared: isShared,
                bookmarkData: dict["bookmarkData"] as? Data,
                paths: paths
            ))
        }
        if containers.isEmpty, let dataUUID, !dataUUID.isEmpty {
            // Legacy upgrade (base `LCAppInfo.containers` getter): synthesize
            // one container from the data UUID. In memory only. Also
            // covers an empty/invalid `LCContainers` array, which the
            // base getter's nil check alone would leave containerless.
            containers.append(GuestContainerRecord.load(
                folderName: dataUUID,
                name: dataUUID,
                isShared: isShared,
                paths: paths
            ))
        }
        return GuestAppRecord(
            id: bundleID,
            bundlePath: bundlePath,
            isShared: isShared,
            displayName: displayName,
            version: infoPlist["CFBundleShortVersionString"] as? String,
            originalBundleIdentifier: appInfo["LCOrignalBundleIdentifier"] as? String,
            isJITNeeded: appInfo["isJITNeeded"] as? Bool ?? false,
            isHidden: appInfo["isHidden"] as? Bool ?? false,
            isLocked: appInfo["isLocked"] as? Bool ?? false,
            classicMode: appInfo["classicMode"] as? Bool ?? false,
            classicModeCache: {
                guard let cache = appInfo["LCClassicModeCache"] as? [String: Any],
                      let mode = cache["defaultClassicMode"] as? Int,
                      let version = cache["systemMajorVersion"] as? Int
                else { return nil }
                return ClassicModeCache(mode: mode, systemMajorVersion: version)
            }(),
            multitaskSpecified: AppMultitaskPreference(
                rawValue: appInfo["MultitaskSpecified"] as? Int ?? 0
            ) ?? .default,
            doUseLCBundleId: appInfo["doUseLCBundleId"] as? Bool ?? false,
            dontSign: appInfo["dontSign"] as? Bool ?? false,
            tweakFolder: appInfo["LCTweakFolder"] as? String,
            dataUUID: dataUUID,
            containers: containers,
            jitLaunchScriptJs: appInfo["jitLaunchScriptJs"] as? String,
            urlSchemes: {
                // Base `LCAppInfo.urlSchemes`: every scheme in every
                // `CFBundleURLTypes` entry, in order.
                guard let urlTypes = infoPlist["CFBundleURLTypes"] as? [[String: Any]] else { return [] }
                return urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
            }(),
            lastLaunched: appInfo["lastLaunched"] as? Date,
            installationDate: appInfo["installationDate"] as? Date,
            remark: (appInfo["remark"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            selectedLanguage: (appInfo["LCSelectedLanguage"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            orientationLock: appInfo["LCOrientationLock"] as? Int ?? 0,
            hideLiveStore: appInfo["hideLiveStore"] as? Bool ?? false,
            dontInjectTweakLoader: appInfo["dontInjectTweakLoader"] as? Bool ?? false,
            dontLoadTweakLoader: appInfo["dontLoadTweakLoader"] as? Bool ?? false,
            doSymlinkInbox: appInfo["doSymlinkInbox"] as? Bool ?? false,
            fixFilePickerNew: appInfo["fixFilePickerNew"] as? Bool ?? false,
            fixLocalNotification: appInfo["fixLocalNotification"] as? Bool ?? false,
            fixBackgroundTaskIdentifiers: appInfo["fixBackgroundTaskIdentifiers"] as? Bool ?? false,
            helperProcessesSupport: appInfo["helperProcessesSupport"] as? Bool ?? false,
            statusBarFix: appInfo["statusBarFix"] as? Bool ?? false,
            spoofSDKVersion: appInfo["spoofSDKVersion"] as? Bool ?? false,
            is32bit: appInfo["is32bit"] as? Bool ?? false,
            selected32BitEmulator: (appInfo["selected32BitEmulator"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// Scan both bundle roots for guest apps. Unreadable bundles are skipped.
    public static func scanAll(paths: RuntimePaths) -> [GuestAppRecord] {
        var records: [GuestAppRecord] = []
        for (root, isShared) in [(paths.bundlePath, false), (paths.lcGroupBundlePath, true)] {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries where entry.pathExtension == "app" {
                if let record = GuestAppRecord.load(bundlePath: entry, isShared: isShared, paths: paths) {
                    records.append(record)
                }
            }
        }
        return records.sorted { ($0.displayName ?? $0.id) < ($1.displayName ?? $1.id) }
    }
}
