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
//   the hint for compatibility with the base format only.
// - D-12 cancels data migration; there is no migration-hook surface.

import Foundation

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
                "keychainGroupId": -1,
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
        let appInfoURL = record.bundlePath.appendingPathComponent("LCAppInfo.plist")
        var appInfo = (NSDictionary(contentsOf: appInfoURL) as? [String: Any]) ?? [:]
        appInfo["LCContainers"] = [["folderName": containerID, "name": containerName]]
        do {
            let data = try PropertyListSerialization.data(
                fromPropertyList: appInfo, format: .binary, options: 0
            )
            try data.write(to: appInfoURL, options: [.atomic])
        } catch {
            throw AppError.storage(reason: LocalizedText.string("container.error.switchFailed", error.localizedDescription))
        }
        // Update the container plist's appIdentifier hint (S5: hint only).
        if var plist = NSDictionary(contentsOf: containerDirectory.appendingPathComponent("LCContainerInfo.plist")) as? [String: Any] {
            plist["appIdentifier"] = bundleID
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
