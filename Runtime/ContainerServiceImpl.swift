// ContainerServiceImpl.swift — LiveStore Phase 3 Wave 1
//
// Filesystem-backed container service. Containers are folders under
// `Data/Application/<folderName>` (private) or the App Group equivalent
// (shared), marked by `LCContainerInfo.plist` (base `LCContainer`).
// No Core Data, no migration (D-12), no signing (Phase 2 owns that).
//
// Security notes:
// - Container IDs are folder names; they are validated to a strict
//   charset before any path is built, so a crafted ID cannot traverse
//   out of the container roots (S4-style traversal, same rule as the
//   Phase 2 install pipeline).
// - `keychainGroupId` / `appIdentifier` in `LCContainerInfo.plist` are
//   HINTS ONLY (S5). This service never treats them as authoritative;
//   the `KeychainGroupRegistry` owns group bindings. `moveApp` updates
//   the hint for compatibility with the base format only. Note the
//   vendored guest bootstrap (`SecItem.m`) still reads the plist value
//   to pick the guest keychain access group, so a newly created
//   container must carry a real, unused group id in `0..<128` (the
//   entitled `…shared` / `…shared.1` … `…shared.127` groups, base
//   `keychainAccessGroupCount`); `-1` would resolve to the unentitled
//   `…shared.-1` group and silently disable the guest keychain hooks.
// - D-12 cancels data migration; there is no migration-hook surface.
//
// P8-016: guest import never created a container, so a freshly
// imported app had no `LCContainers` and launch failed with
// "app has no container". `GuestContainerProvisioner` below is the
// single place that creates + assigns a default container; the
// install pipeline and launch self-healing both go through it.

import Foundation

/// Creates and assigns a default container for a guest bundle that
/// has none (P8-016), mirroring base `LCAppModel.runApp`: when
/// `uiContainers` is empty the base creates a container whose folder
/// is a fresh UUID under `Data/Application/<uuid>` (shared root for
/// shared bundles), writes `LCContainerInfo.plist`
/// (`appIdentifier` / `name` / `keychainGroupId` /
/// `isolateAppGroup` / `spoofIdentifierForVendor`), stores the entry
/// in the bundle's `LCAppInfo.plist` `LCContainers`, and points
/// `LCDataUUID` at it. Two deliberate differences: the display name
/// is the app's display name instead of the UUID (the base's
/// settings-created containers are named that way too), and the
/// keychain group is the smallest unused id instead of a random one
/// (base settings flow picks an unused group; random can collide).
///
/// Idempotent: a bundle that already has a usable container keeps
/// it (and its data) untouched apart from healing a missing
/// container folder / info plist / `LCDataUUID`. A legacy bundle
/// with only `LCDataUUID` gets that folder materialized as its
/// container (base `LCAppInfo.containers` upgrade), preserving any
/// data already inside it.
public enum GuestContainerProvisioner {

    /// Entitled guest keychain access groups (`…shared` is 0,
    /// `…shared.1` … `…shared.127`); base `keychainAccessGroupCount`.
    public static let keychainAccessGroupCount = 128

    /// Ensure the bundle at `bundlePath` has at least one container,
    /// creating and assigning a default one when it has none.
    ///
    /// - Parameters:
    ///   - bundlePath: The guest `.app` folder.
    ///   - bundleID: The guest Bundle ID (written as the container
    ///     plist's `appIdentifier` hint for a new container).
    ///   - displayName: Name for a newly created container; falls
    ///     back to the folder name when nil/empty.
    ///   - isShared: Shared bundle (App Group) or private; only
    ///     recorded on the returned record — `dataRoot` decides
    ///     where the folder actually lives.
    ///   - dataRoot: `Data/Application` root matching the bundle
    ///     (shared: `RuntimePaths.lcGroupDataPath`, private:
    ///     `RuntimePaths.dataPath`).
    ///   - additionalDataRoots: Other container roots scanned only
    ///     to avoid reusing a keychain group id.
    /// - Returns: The bundle's current (first) container.
    /// - Throws: `AppError.storage` when the container folder or
    ///   either plist cannot be written.
    @discardableResult
    public static func ensureDefaultContainer(
        bundlePath: URL,
        bundleID: String,
        displayName: String?,
        isShared: Bool,
        dataRoot: URL,
        additionalDataRoots: [URL] = []
    ) throws -> GuestContainerRecord {
        let appInfoURL = bundlePath.appendingPathComponent("LCAppInfo.plist")
        var appInfo = (NSDictionary(contentsOf: appInfoURL) as? [String: Any]) ?? [:]
        let entries = validContainerEntries(appInfo["LCContainers"])
        let legacyDataUUID = (appInfo["LCDataUUID"] as? String)
            .flatMap { isValidFolderName($0) ? $0 : nil }

        if let current = entries.first {
            // Already assigned: keep the container and its data.
            // Only heal what launch needs but is missing — the
            // folder / info plist (e.g. data deleted out from under
            // the app) and the `LCDataUUID` bootstrap fallback.
            // Bookmark containers live outside `dataRoot`; never
            // create a shadow folder for them.
            if current.bookmarkData == nil {
                try ensureContainerFolder(
                    folderName: current.folderName,
                    name: current.name,
                    bundleID: bundleID,
                    dataRoot: dataRoot,
                    additionalDataRoots: additionalDataRoots
                )
            }
            if legacyDataUUID == nil {
                appInfo["LCDataUUID"] = current.folderName
                try writePlist(appInfo, to: appInfoURL)
            }
            return record(for: current, isShared: isShared, dataRoot: dataRoot)
        }

        // No usable container: reuse the legacy data folder when
        // there is one (its data is the app's data), else mint a
        // fresh UUID folder like base `runApp`.
        let folderName = legacyDataUUID ?? UUID().uuidString
        let trimmedName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmedName?.isEmpty == false) ? trimmedName! : folderName
        try ensureContainerFolder(
            folderName: folderName,
            name: name,
            bundleID: bundleID,
            dataRoot: dataRoot,
            additionalDataRoots: additionalDataRoots
        )
        appInfo["LCContainers"] = [["folderName": folderName, "name": name]]
        appInfo["LCDataUUID"] = folderName
        try writePlist(appInfo, to: appInfoURL)
        return GuestContainerRecord.load(
            folderName: folderName, name: name, isShared: isShared,
            paths: paths(dataRoot: dataRoot, isShared: isShared)
        )
    }

    /// Smallest keychain group id in `0..<128` not used by any
    /// container plist under `dataRoots`. Falls back to 0 (the
    /// shared base group) when every group is taken — the guest
    /// still launches, its keychain just shares the base group,
    /// which beats refusing to provision a container at all.
    public static func freeKeychainGroupId(dataRoots: [URL]) -> Int {
        var used: Set<Int> = []
        for root in dataRoots {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries {
                let plistURL = entry.appendingPathComponent("LCContainerInfo.plist")
                if let plist = NSDictionary(contentsOf: plistURL) as? [String: Any],
                   let groupId = plist["keychainGroupId"] as? Int {
                    used.insert(groupId)
                }
            }
        }
        return (0..<keychainAccessGroupCount).first { !used.contains($0) } ?? 0
    }

    /// Container folder names are path components; reject anything
    /// that could escape the data root (same charset rule as
    /// `ContainerServiceImpl.validateContainerID`).
    static func isValidFolderName(_ folderName: String) -> Bool {
        !folderName.isEmpty
            && folderName.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    // MARK: - Private

    private struct ContainerEntry {
        var folderName: String
        var name: String
        var bookmarkData: Data?
    }

    /// `LCContainers` entries that can actually be launched:
    /// dictionary entries with a valid `folderName`. Mirrors
    /// `GuestAppRecord.load` (which additionally synthesizes one
    /// from `LCDataUUID`).
    private static func validContainerEntries(_ raw: Any?) -> [ContainerEntry] {
        guard let dicts = raw as? [[String: Any]] else { return [] }
        return dicts.compactMap { dict in
            guard let folderName = dict["folderName"] as? String,
                  isValidFolderName(folderName) else { return nil }
            return ContainerEntry(
                folderName: folderName,
                name: dict["name"] as? String ?? folderName,
                bookmarkData: dict["bookmarkData"] as? Data
            )
        }
    }

    /// Create the container folder and its `LCContainerInfo.plist`
    /// when missing. An existing plist (and any data in the folder)
    /// is left exactly as it is.
    private static func ensureContainerFolder(
        folderName: String,
        name: String,
        bundleID: String,
        dataRoot: URL,
        additionalDataRoots: [URL]
    ) throws {
        let directory = dataRoot.appendingPathComponent(folderName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.createFailed", error.localizedDescription))
        }
        let plistURL = directory.appendingPathComponent("LCContainerInfo.plist")
        guard !FileManager.default.fileExists(atPath: plistURL.path) else { return }
        try writePlist([
            "appIdentifier": bundleID,
            "name": name,
            "keychainGroupId": freeKeychainGroupId(dataRoots: [dataRoot] + additionalDataRoots),
            "isolateAppGroup": false,
            "spoofIdentifierForVendor": false,
        ], to: plistURL)
    }

    private static func record(
        for entry: ContainerEntry, isShared: Bool, dataRoot: URL
    ) -> GuestContainerRecord {
        GuestContainerRecord.load(
            folderName: entry.folderName, name: entry.name, isShared: isShared,
            bookmarkData: entry.bookmarkData,
            paths: paths(dataRoot: dataRoot, isShared: isShared)
        )
    }

    /// `GuestContainerRecord.load` resolves the container folder
    /// from `RuntimePaths`; rebuild paths whose matching data root
    /// is exactly `dataRoot` so the record points at the folder
    /// just provisioned (the install pipeline knows its data root
    /// but has no `RuntimePaths`).
    private static func paths(dataRoot: URL, isShared: Bool) -> RuntimePaths {
        // dataRoot is `<root>/Data/Application`; RuntimePaths appends
        // `Data/Application` to docRoot, or `LiveStore/Data/Application`
        // to groupRoot.
        if isShared {
            let liveStoreRoot = dataRoot.deletingLastPathComponent().deletingLastPathComponent()
            return RuntimePaths(docRoot: dataRoot, groupRoot: liveStoreRoot.deletingLastPathComponent())
        }
        let docRoot = dataRoot.deletingLastPathComponent().deletingLastPathComponent()
        return RuntimePaths(docRoot: docRoot, groupRoot: docRoot)
    }

    private static func writePlist(_ dict: [String: Any], to url: URL) throws {
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: dict, format: .binary, options: 0
            )
            try data.write(to: url, options: [.atomic])
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.writeInfoFailed", error.localizedDescription))
        }
    }
}

/// Filesystem-backed `ContainerService`.
public final class ContainerServiceImpl: ContainerService, @unchecked Sendable {

    private let paths: RuntimePaths

    public init(paths: RuntimePaths = .standard) {
        self.paths = paths
    }

    // MARK: - ContainerService

    public func createContainer(name: String) async throws -> ContainerInfo {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppError.validation(reason: LocalizedText.string("container.error.nameEmpty"))
        }
        let folderName = UUID().uuidString
        let directory = paths.dataPath.appendingPathComponent(folderName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try writeContainerInfoPlist(at: directory, fields: [
                "appIdentifier": "",
                "name": trimmed,
                // A real unused group, not -1: the guest bootstrap
                // resolves -1 to the unentitled `…shared.-1`
                // keychain group (see file header).
                "keychainGroupId": GuestContainerProvisioner.freeKeychainGroupId(
                    dataRoots: [paths.dataPath, paths.lcGroupDataPath]
                ),
                "isolateAppGroup": false,
                "spoofIdentifierForVendor": false,
            ])
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.createFailed", error.localizedDescription))
        }
        return ContainerInfo(id: folderName, name: trimmed, appIdentifiers: [], isShared: false)
    }

    public func listContainers() async throws -> [ContainerInfo] {
        let guests = GuestAppRecord.scanAll(paths: paths)
        var infos: [ContainerInfo] = []
        for (root, isShared) in [(paths.dataPath, false), (paths.lcGroupDataPath, true)] {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries {
                let plistURL = entry.appendingPathComponent("LCContainerInfo.plist")
                guard FileManager.default.fileExists(atPath: plistURL.path),
                      let plist = NSDictionary(contentsOf: plistURL) as? [String: Any] else { continue }
                let folderName = entry.lastPathComponent
                let name = plist["name"] as? String ?? folderName
                let appIdentifiers = guests
                    .filter { $0.containers.contains { $0.folderName == folderName } }
                    .map(\.id)
                infos.append(ContainerInfo(
                    id: folderName, name: name, appIdentifiers: appIdentifiers, isShared: isShared
                ))
            }
        }
        return infos.sorted { $0.name < $1.name }
    }

    public func deleteContainer(containerID: String, deleteData: Bool) async throws {
        try validateContainerID(containerID)
        guard let (directory, _) = containerDirectory(containerID: containerID) else {
            throw AppError.validation(reason: LocalizedText.string("container.error.notFound", containerID))
        }
        do {
            if deleteData {
                try FileManager.default.removeItem(at: directory)
            } else {
                // Keep the data on disk; only unlist the container by
                // removing its marker plist.
                try FileManager.default.removeItem(
                    at: directory.appendingPathComponent("LCContainerInfo.plist")
                )
            }
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.deleteFailed", error.localizedDescription))
        }
    }

    public func moveApp(bundleID: String, toContainer containerID: String) async throws {
        try BundleIDValidator.validate(bundleID)
        try validateContainerID(containerID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }) else {
            throw AppError.validation(reason: LocalizedText.string("runtime.error.appNotFound", bundleID))
        }
        guard let (containerDirectory, _) = containerDirectory(containerID: containerID) else {
            throw AppError.validation(reason: LocalizedText.string("container.error.notFound", containerID))
        }
        let containerName: String
        if let plist = NSDictionary(contentsOf: containerDirectory.appendingPathComponent("LCContainerInfo.plist")) as? [String: Any],
           let name = plist["name"] as? String {
            containerName = name
        } else {
            containerName = containerID
        }
        // Re-read the app's plist (don't trust the in-memory record for
        // keys this service doesn't model), replace its container list
        // with the single target container, and write it back.
        // `LCDataUUID` follows the target: it is the bootstrap's
        // fallback when no selected container is recorded, so leaving
        // it pointing at the previous container would launch the app
        // into the old data folder.
        let appInfoURL = record.bundlePath.appendingPathComponent("LCAppInfo.plist")
        var appInfo = (NSDictionary(contentsOf: appInfoURL) as? [String: Any]) ?? [:]
        appInfo["LCContainers"] = [["folderName": containerID, "name": containerName]]
        appInfo["LCDataUUID"] = containerID
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: appInfo, format: .binary, options: 0
            )
            try data.write(to: appInfoURL, options: [.atomic])
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.switchFailed", error.localizedDescription))
        }
        // Update the container plist's appIdentifier hint (S5: hint only).
        // Heal a missing/invalid keychain group at the same time:
        // containers created before P8-016 carry -1, which the guest
        // bootstrap resolves to an unentitled keychain group.
        if var plist = NSDictionary(contentsOf: containerDirectory.appendingPathComponent("LCContainerInfo.plist")) as? [String: Any] {
            plist["appIdentifier"] = bundleID
            let groupId = plist["keychainGroupId"] as? Int ?? -1
            if !(0..<GuestContainerProvisioner.keychainAccessGroupCount).contains(groupId) {
                plist["keychainGroupId"] = GuestContainerProvisioner.freeKeychainGroupId(
                    dataRoots: [paths.dataPath, paths.lcGroupDataPath]
                )
            }
            do {
                try writeContainerInfoPlist(at: containerDirectory, fields: plist)
            } catch let error as AppError {
                throw error
            } catch {
                throw AppError.storage(reason: LocalizedText.string("container.error.updateInfoFailed", error.localizedDescription))
            }
        }
    }

    public func containerStorageSize(containerID: String) async throws -> Int64 {
        try validateContainerID(containerID)
        guard let (directory, _) = containerDirectory(containerID: containerID) else {
            throw AppError.validation(reason: LocalizedText.string("container.error.notFound", containerID))
        }
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) else {
            throw AppError.storage(reason: LocalizedText.string("container.error.readDirectoryFailed", containerID))
        }
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Per-app queries (P8-016, for the container UI)
    //
    // Not yet on the `ContainerService` protocol: adding protocol
    // requirements is the coordinator's serial step (this impl is
    // the only conformer, so it is a declaration-only change).
    // Until then these are reachable on the concrete type only.

    /// Containers assigned to an app, in `LCContainers` order —
    /// the first entry is the app's current container, the one
    /// launch uses. Empty when the app has no container (launch
    /// self-heals by provisioning a default; see
    /// `ensureDefaultContainer(forApp:)`). Pair with
    /// `containerStorageSize(containerID:)` for per-container size.
    public func containers(forApp bundleID: String) async throws -> [ContainerInfo] {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }) else {
            throw AppError.validation(reason: LocalizedText.string("runtime.error.appNotFound", bundleID))
        }
        return record.containers.map { container in
            ContainerInfo(
                id: container.folderName,
                name: container.name,
                appIdentifiers: [bundleID],
                isShared: container.isShared
            )
        }
    }

    /// The app's current container, or nil when it has none.
    public func currentContainer(forApp bundleID: String) async throws -> ContainerInfo? {
        try await containers(forApp: bundleID).first
    }

    /// Assign a default container to an app that has none (no-op
    /// returning the current container when it already has one).
    /// Same provisioning the install pipeline and launch
    /// self-healing use, exposed for an explicit UI action.
    @discardableResult
    public func ensureDefaultContainer(forApp bundleID: String) async throws -> ContainerInfo {
        try BundleIDValidator.validate(bundleID)
        guard let record = GuestAppRecord.scanAll(paths: paths).first(where: { $0.id == bundleID }) else {
            throw AppError.validation(reason: LocalizedText.string("runtime.error.appNotFound", bundleID))
        }
        let container = try GuestContainerProvisioner.ensureDefaultContainer(
            bundlePath: record.bundlePath,
            bundleID: bundleID,
            displayName: record.displayName,
            isShared: record.isShared,
            dataRoot: record.isShared ? paths.lcGroupDataPath : paths.dataPath,
            additionalDataRoots: [record.isShared ? paths.dataPath : paths.lcGroupDataPath]
        )
        return ContainerInfo(
            id: container.folderName,
            name: container.name,
            appIdentifiers: [bundleID],
            isShared: container.isShared
        )
    }


    // MARK: - Helpers

    /// Container IDs are folder names. Reject anything that could escape
    /// the container roots (S4-style traversal defense).
    private func validateContainerID(_ containerID: String) throws {
        guard !containerID.isEmpty,
              containerID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw AppError.validation(reason: LocalizedText.string("container.error.invalidID", containerID))
        }
    }

    /// Locate a container folder in either root. Private first.
    private func containerDirectory(containerID: String) -> (URL, Bool)? {
        for (root, isShared) in [(paths.dataPath, false), (paths.lcGroupDataPath, true)] {
            let directory = root.appendingPathComponent(containerID, isDirectory: true)
            if FileManager.default.fileExists(atPath: directory.path) {
                return (directory, isShared)
            }
        }
        return nil
    }

    private func writeContainerInfoPlist(at directory: URL, fields: [String: Any]) throws {
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: fields, format: .binary, options: 0
            )
            try data.write(
                to: directory.appendingPathComponent("LCContainerInfo.plist"),
                options: [.atomic]
            )
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.writeInfoFailed", error.localizedDescription))
        }
    }
}
