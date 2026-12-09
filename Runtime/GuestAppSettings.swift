// GuestAppSettings.swift — per-app guest settings read/write
//
// The editable per-app settings backed by `LCAppInfo.plist`
// (base `LCAppInfo` properties / `LCAppSettingsView` fields),
// plus the tweak-folder catalog the settings UI picks from.
// Read goes through `GuestAppRecord` parsing; write is a
// read-modify-write of the plist that preserves keys this type
// does not model (containers, dates, caches, patch revision…).
//
// Empty-string semantics mirror the base setters:
// `selectedLanguage` / `remark` / `selected32BitEmulator`
// remove their key when empty; `tweakFolder` nil or empty
// removes `LCTweakFolder`.

import Foundation

/// Editable per-app guest settings.
public struct GuestAppSettings: Sendable, Equatable {
    public var isHidden: Bool
    public var isLocked: Bool
    public var classicMode: Bool
    public var multitaskSpecified: AppMultitaskPreference
    public var isJITNeeded: Bool
    public var jitLaunchScriptJs: String?
    public var doUseLCBundleId: Bool
    public var dontSign: Bool
    public var tweakFolder: String?
    /// `LCSelectedLanguage`; nil = follow system.
    public var selectedLanguage: String?
    public var remark: String?
    /// `LCOrientationLock` raw value; 0 = none.
    public var orientationLock: Int
    public var hideLiveStore: Bool
    public var dontInjectTweakLoader: Bool
    public var dontLoadTweakLoader: Bool
    public var doSymlinkInbox: Bool
    public var fixFilePickerNew: Bool
    public var fixLocalNotification: Bool
    public var fixBackgroundTaskIdentifiers: Bool
    public var helperProcessesSupport: Bool
    public var statusBarFix: Bool
    public var spoofSDKVersion: Bool
    public var is32bit: Bool
    public var selected32BitEmulator: String?

    public init(
        isHidden: Bool = false,
        isLocked: Bool = false,
        classicMode: Bool = false,
        multitaskSpecified: AppMultitaskPreference = .default,
        isJITNeeded: Bool = false,
        jitLaunchScriptJs: String? = nil,
        doUseLCBundleId: Bool = false,
        dontSign: Bool = false,
        tweakFolder: String? = nil,
        selectedLanguage: String? = nil,
        remark: String? = nil,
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
        self.isHidden = isHidden
        self.isLocked = isLocked
        self.classicMode = classicMode
        self.multitaskSpecified = multitaskSpecified
        self.isJITNeeded = isJITNeeded
        self.jitLaunchScriptJs = jitLaunchScriptJs
        self.doUseLCBundleId = doUseLCBundleId
        self.dontSign = dontSign
        self.tweakFolder = tweakFolder
        self.selectedLanguage = selectedLanguage
        self.remark = remark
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

    /// Settings snapshot from a parsed guest record.
    public init(record: GuestAppRecord) {
        self.init(
            isHidden: record.isHidden,
            isLocked: record.isLocked,
            classicMode: record.classicMode,
            multitaskSpecified: record.multitaskSpecified,
            isJITNeeded: record.isJITNeeded,
            jitLaunchScriptJs: record.jitLaunchScriptJs,
            doUseLCBundleId: record.doUseLCBundleId,
            dontSign: record.dontSign,
            tweakFolder: record.tweakFolder,
            selectedLanguage: record.selectedLanguage,
            remark: record.remark,
            orientationLock: record.orientationLock,
            hideLiveStore: record.hideLiveStore,
            dontInjectTweakLoader: record.dontInjectTweakLoader,
            dontLoadTweakLoader: record.dontLoadTweakLoader,
            doSymlinkInbox: record.doSymlinkInbox,
            fixFilePickerNew: record.fixFilePickerNew,
            fixLocalNotification: record.fixLocalNotification,
            fixBackgroundTaskIdentifiers: record.fixBackgroundTaskIdentifiers,
            helperProcessesSupport: record.helperProcessesSupport,
            statusBarFix: record.statusBarFix,
            spoofSDKVersion: record.spoofSDKVersion,
            is32bit: record.is32bit,
            selected32BitEmulator: record.selected32BitEmulator
        )
    }

    /// Apply these settings onto an `LCAppInfo.plist` dictionary,
    /// preserving unmodelled keys. Pure; unit-tested directly.
    public func applied(to appInfo: [String: Any]) -> [String: Any] {
        var result = appInfo
        result["isHidden"] = isHidden
        result["isLocked"] = isLocked
        result["classicMode"] = classicMode
        result["MultitaskSpecified"] = multitaskSpecified.rawValue
        result["isJITNeeded"] = isJITNeeded
        setOrRemove(&result, "jitLaunchScriptJs", jitLaunchScriptJs)
        result["doUseLCBundleId"] = doUseLCBundleId
        result["dontSign"] = dontSign
        setOrRemove(&result, "LCTweakFolder", tweakFolder)
        setOrRemove(&result, "LCSelectedLanguage", selectedLanguage)
        setOrRemove(&result, "remark", remark)
        result["LCOrientationLock"] = orientationLock
        result["hideLiveStore"] = hideLiveStore
        result["dontInjectTweakLoader"] = dontInjectTweakLoader
        result["dontLoadTweakLoader"] = dontLoadTweakLoader
        result["doSymlinkInbox"] = doSymlinkInbox
        result["fixFilePickerNew"] = fixFilePickerNew
        result["fixLocalNotification"] = fixLocalNotification
        result["fixBackgroundTaskIdentifiers"] = fixBackgroundTaskIdentifiers
        result["helperProcessesSupport"] = helperProcessesSupport
        result["statusBarFix"] = statusBarFix
        result["spoofSDKVersion"] = spoofSDKVersion
        result["is32bit"] = is32bit
        setOrRemove(&result, "selected32BitEmulator", selected32BitEmulator)
        return result
    }

    private func setOrRemove(
        _ dict: inout [String: Any], _ key: String, _ value: String?
    ) {
        if let value, !value.isEmpty {
            dict[key] = value
        } else {
            dict.removeValue(forKey: key)
        }
    }
}

/// Load / save `GuestAppSettings` for an installed guest.
public enum GuestAppSettingsStore {

    /// Current settings for a guest.
    /// - Throws: `AppError.validation` when the guest is not found.
    public static func load(
        bundleID: String, paths: RuntimePaths = .standard
    ) throws -> GuestAppSettings {
        GuestAppSettings(record: try record(bundleID: bundleID, paths: paths))
    }

    /// Persist settings to the guest's `LCAppInfo.plist`,
    /// preserving unmodelled keys.
    /// - Throws: `AppError.validation` when the guest is not
    ///   found, `AppError.storage` when the plist cannot be written.
    public static func save(
        _ settings: GuestAppSettings,
        bundleID: String,
        paths: RuntimePaths = .standard
    ) throws {
        let record = try record(bundleID: bundleID, paths: paths)
        let appInfoURL = record.bundlePath.appendingPathComponent("LCAppInfo.plist")
        let existing = (NSDictionary(contentsOf: appInfoURL) as? [String: Any]) ?? [:]
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: settings.applied(to: existing),
                format: .binary, options: 0
            )
            try data.write(to: appInfoURL, options: [.atomic])
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.updateInfoFailed", error.localizedDescription))
        }
    }

    private static func record(
        bundleID: String, paths: RuntimePaths
    ) throws -> GuestAppRecord {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths)
            .first(where: { $0.id == bundleID }) else {
            throw AppError.validation(reason: LocalizedText.string("runtime.error.appNotFound", bundleID))
        }
        return record
    }
}

/// Tweak folder catalog for the per-app settings picker.
public enum TweakFolderCatalog {

    /// Tweak folder names available for assignment: directories
    /// under the private and shared `Tweaks` roots, deduplicated
    /// and sorted. A `.disabled` suffix is stripped (base
    /// `tweakFolderNames` loading: `Foo.disabled` is folder
    /// `Foo`, currently disabled). Hidden entries are skipped.
    public static func listTweakFolders(
        paths: RuntimePaths = .standard
    ) -> [String] {
        var names: Set<String> = []
        for root in [paths.tweakPath, paths.lcGroupTweakPath] {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries {
                guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                else { continue }
                var name = entry.lastPathComponent
                if name.hasSuffix(".disabled") {
                    name = String(name.dropLast(".disabled".count))
                }
                if !name.isEmpty {
                    names.insert(name)
                }
            }
        }
        return names.sorted()
    }
}
