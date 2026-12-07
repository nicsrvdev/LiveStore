// RuntimePaths.swift — LiveStore Phase 3 Wave 1
//
// Runtime filesystem layout. Mirrors the base `LCPath`
// (LiveContainerSwiftUI/Utilities/Shared.swift) with one change: no ObjC
// dependency. The App Group path comes from
// `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` instead
// of `LCSharedUtils.appGroupPath()`; the fallback when no group is
// reachable is the Documents folder, exactly as in the base.
//
// Testable: services take a `RuntimePaths` value; tests inject a temporary
// root instead of the real Documents folder.

import Foundation

/// Runtime filesystem paths (guest bundles, containers, tweaks).
public struct RuntimePaths: Sendable, Equatable {

    /// Documents root (base `LCPath.docPath`).
    public let docRoot: URL
    /// App Group container URL, if the group is reachable.
    public let groupRoot: URL?

    /// - Parameters:
    ///   - docRoot: Documents root; nil computes it from FileManager.
    ///   - groupRoot: App Group container URL; nil computes it from
    ///     FileManager (nil when the group is unreachable, e.g. no
    ///     entitlement on a simulator host).
    public init(docRoot: URL? = nil, groupRoot: URL? = nil) {
        self.docRoot = docRoot
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).last
            ?? FileManager.default.temporaryDirectory
        if let groupRoot {
            self.groupRoot = groupRoot
        } else {
            self.groupRoot = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: Configuration.appGroupIdentifier
            )
        }
    }

    /// Standard paths for the running app.
    public static let standard = RuntimePaths()

    /// Documents root.
    public var docPath: URL { docRoot }
    /// Guest bundles installed in the host sandbox.
    public var bundlePath: URL { docRoot.appendingPathComponent("Applications", isDirectory: true) }
    /// Private container data.
    public var dataPath: URL { docRoot.appendingPathComponent("Data/Application", isDirectory: true) }
    /// Private App Group data.
    public var appGroupPath: URL { docRoot.appendingPathComponent("Data/AppGroup", isDirectory: true) }
    /// Tweak folder in the host sandbox.
    public var tweakPath: URL { docRoot.appendingPathComponent("Tweaks", isDirectory: true) }

    /// App Group LiveContainer root; falls back to Documents when the group
    /// is unreachable (base behavior).
    public var lcGroupDocPath: URL {
        if let groupRoot {
            return groupRoot.appendingPathComponent("LiveContainer", isDirectory: true)
        }
        return docRoot
    }

    /// Guest bundles installed in the App Group (shared).
    public var lcGroupBundlePath: URL {
        lcGroupDocPath.appendingPathComponent("Applications", isDirectory: true)
    }

    /// Shared container data.
    public var lcGroupDataPath: URL {
        lcGroupDocPath.appendingPathComponent("Data/Application", isDirectory: true)
    }

    /// Shared App Group data.
    public var lcGroupAppGroupPath: URL {
        lcGroupDocPath.appendingPathComponent("Data/AppGroup", isDirectory: true)
    }

    /// Shared tweak folder.
    public var lcGroupTweakPath: URL {
        lcGroupDocPath.appendingPathComponent("Tweaks", isDirectory: true)
    }

    /// Create the App Group runtime directories if missing.
    public func ensureAppGroupPaths() throws {
        let fm = FileManager.default
        for path in [lcGroupBundlePath, lcGroupDataPath, lcGroupTweakPath] {
            if !fm.fileExists(atPath: path.path) {
                try fm.createDirectory(at: path, withIntermediateDirectories: true)
            }
        }
    }
}
