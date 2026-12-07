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
//   `remark`.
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
    /// Last launch date.
    public var lastLaunched: Date?
    /// Installation date.
    public var installationDate: Date?
    /// User remark.
    public var remark: String?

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
        multitaskSpecified: AppMultitaskPreference = .default,
        doUseLCBundleId: Bool = false,
        dontSign: Bool = false,
        tweakFolder: String? = nil,
        dataUUID: String? = nil,
        containers: [GuestContainerRecord] = [],
        jitLaunchScriptJs: String? = nil,
        lastLaunched: Date? = nil,
        installationDate: Date? = nil,
        remark: String? = nil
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
        self.multitaskSpecified = multitaskSpecified
        self.doUseLCBundleId = doUseLCBundleId
        self.dontSign = dontSign
        self.tweakFolder = tweakFolder
        self.dataUUID = dataUUID
        self.containers = containers
        self.jitLaunchScriptJs = jitLaunchScriptJs
        self.lastLaunched = lastLaunched
        self.installationDate = installationDate
        self.remark = remark
    }

    /// Path of this bundle relative to its Applications root
    /// (e.g. `Guest.app`). This is what the base writes as the `selected`
    /// UserDefaults key on launch (`LCAppModel.runApp`).
    public var relativeBundlePath: String {
        bundlePath.lastPathComponent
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
        if let containerDicts {
            for dict in containerDicts {
                guard let folderName = dict["folderName"] as? String else { continue }
                containers.append(GuestContainerRecord.load(
                    folderName: folderName,
                    name: dict["name"] as? String ?? folderName,
                    isShared: isShared,
                    bookmarkData: dict["bookmarkData"] as? Data,
                    paths: paths
                ))
            }
        } else if let dataUUID {
            // Legacy upgrade (base `LCAppInfo.containers` getter): synthesize
            // one container from the data UUID. In memory only.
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
            multitaskSpecified: AppMultitaskPreference(
                rawValue: appInfo["MultitaskSpecified"] as? Int ?? 0
            ) ?? .default,
            doUseLCBundleId: appInfo["doUseLCBundleId"] as? Bool ?? false,
            dontSign: appInfo["dontSign"] as? Bool ?? false,
            tweakFolder: appInfo["LCTweakFolder"] as? String,
            dataUUID: dataUUID,
            containers: containers,
            jitLaunchScriptJs: appInfo["jitLaunchScriptJs"] as? String,
            lastLaunched: appInfo["lastLaunched"] as? Date,
            installationDate: appInfo["installationDate"] as? Date,
            remark: appInfo["remark"] as? String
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
