// TweakSigner.swift — LiveStore Phase 3 Wave L (L3 block (b))
//
// Guest tweak signing, ported verbatim from base
// `LCUtils.signTweaks` (`LiveContainerSwiftUI/Utilities/
// LCUtilsExtensions.swift:13-119`), with the signing itself routed
// through the Phase 2 SPI instead of base `LCUtils.signFilesWithURLs:`
// (plaintext certificate, forbidden by D-10).
//
// The certificate gate is still `LCSharedUtils.certificatePassword()`
// (presence only, no bytes read). The file signer is injected so tests
// can record the files without a real certificate; production passes a
// closure over `GuestSigningBridge.shared.signFiles`.

import Foundation

/// Guest tweak (.dylib / .framework executable) signing.
public enum TweakSigner {

    /// What `signTweaks` actually did. Callers that only care about
    /// success/failure can ignore the result (@discardableResult);
    /// callers that record "signed" state must use it, because
    /// `signTweaks` returns without signing (and without throwing)
    /// when there is no certificate password or nothing to sign —
    /// treating that silent return as "signed" leaves the file
    /// unsigned forever. (Base comment, kept.)
    public enum Outcome: Equatable {
        case signed(count: Int)
        case alreadySigned
        case noFiles
        case skippedNoCertificate
        case skippedFolderMissing

        public var didSign: Bool {
            if case .signed = self { return true }
            return false
        }
    }

    /// Signs the given Mach-O files with the active certificate.
    public typealias FileSigner = @Sendable ([URL]) async throws -> Void

    /// Sign the signable files in a tweak folder.
    ///
    /// - Parameters:
    ///   - tweakFolderURL: tweak folder to scan.
    ///   - force: re-sign even when the signature is still valid.
    ///   - hasCertificate: certificate gate (default: the real
    ///     `LCSharedUtils.certificatePassword()` presence check).
    ///   - fileSigner: signs the collected files (production: the
    ///     `GuestSigningBridge` file-signing closure).
    /// - Returns: what actually happened (see `Outcome`).
    /// - Throws: reading the folder fails, or the file signer fails.
    ///   A missing folder with no `.disabled` sibling throws, exactly
    ///   as in base (`contentsOfDirectory` on a missing path).
    @discardableResult
    public static func signTweaks(
        tweakFolderURL: URL,
        force: Bool = false,
        hasCertificate: @escaping @Sendable () -> Bool = { LCSharedUtils.certificatePassword() != nil },
        fileSigner: FileSigner
    ) async throws -> Outcome {
        guard hasCertificate() else {
            return .skippedNoCertificate
        }
        let fm = FileManager.default
        // a disabled folder is renamed to .disabled; skip it, it gets signed again once re-enabled
        if !fm.fileExists(atPath: tweakFolderURL.path) {
            let disabledURL = tweakFolderURL.deletingLastPathComponent().appendingPathComponent(tweakFolderURL.lastPathComponent + ".disabled")
            if fm.fileExists(atPath: disabledURL.path) {
                return .skippedFolderMissing
            }
        }
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: tweakFolderURL.path, isDirectory: &isFolder) && !isFolder.boolValue {
            return .skippedFolderMissing
        }

        // check if re-sign is needed
        // if signature is invalid, we need to re-sign. dylib and framework's main binary are supported
        let fileURLs = try fm.contentsOfDirectory(at: tweakFolderURL, includingPropertiesForKeys: nil)

        var signableFiles: [URL] = []
        var filesToSign: [URL] = []

        for fileURL in fileURLs {
            var fileURL = fileURL
            let attributes = try fm.attributesOfItem(atPath: fileURL.path)
            let fileType = attributes[.type] as? FileAttributeType
            if fileType != FileAttributeType.typeDirectory && fileType != FileAttributeType.typeRegular {
                continue
            }
            let name = fileURL.lastPathComponent
            let baseName = name.hasSuffix(".disabled") ? String(name.dropLast(".disabled".count)) : name
            if fileType == FileAttributeType.typeDirectory {
                if !baseName.hasSuffix(".framework") {
                    continue
                }
                guard let frameworkBundle = Bundle(url: fileURL), let executableURL = frameworkBundle.executableURL else {
                    continue
                }
                // Bundle.executableURL may be relative to the bundle
                // URL ("Foo -- file:///.../Foo.framework/"); normalize
                // so downstream path handling and comparisons see the
                // absolute file URL (CI 48033487854).
                fileURL = executableURL.absoluteURL.standardizedFileURL
            } else if fileType == FileAttributeType.typeRegular && !baseName.hasSuffix(".dylib") {
                continue
            }

            signableFiles.append(fileURL)
            if !force, checkCodeSignature((fileURL.path as NSString).utf8String) {
                continue
            }

            filesToSign.append(fileURL)
        }

        if signableFiles.isEmpty {
            return .noFiles
        }
        if filesToSign.isEmpty {
            return .alreadySigned
        }

        for fileURL in filesToSign {
            LCPatchAppBundleFixupARM64eSlice(fileURL)
        }

        try await fileSigner(filesToSign)
        return .signed(count: filesToSign.count)
    }
}
