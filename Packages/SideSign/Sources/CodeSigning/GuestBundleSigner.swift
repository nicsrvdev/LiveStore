//
//  GuestBundleSigner.swift
//  SideSign
//
//  Signing for a guest `.app` that runs inside the host process
//  (LiveContainer-style), as opposed to a sideloaded app that gets
//  installed by installd. The guest is validated in-process with
//  `F_ADDFILESIGS_RETURN` + `F_CHECK_LV` (library validation): the
//  signature must be intact and its team must match the host
//  process's team.
//
//  This signer reproduces the bare-signing shape base
//  LiveContainer gets from ZSign, which is the shape library
//  validation accepts for a guest whose main executable has been
//  patched to `MH_DYLIB`:
//
//  - Every Mach-O in the guest (main bundle, nested bundles,
//    loose files) is signed with the *host* bundle identifier
//    exactly as the host process reports it
//    (`Bundle.main.bundleIdentifier`, including any suffix the
//    sideload re-signing added) as its CodeDirectory identifier.
//  - No entitlements at all: no entitlements blob and no DER
//    entitlements blob. An entitled `MH_DYLIB` with no
//    provisioning profile backing it is rejected by AMFI
//    (`F_ADDFILESIGS_RETURN` errno 1) even when the team matches.
//  - No provisioning profile is written into the guest bundle,
//    and no resource directory is built or sealed: the superblob
//    holds exactly CodeDirectory, requirements and CMS. The
//    special slots are the designated requirement (slot 2) and,
//    when the Mach-O carries a `__TEXT,__info_plist` section, its
//    hash in slot 1 — ZSign seals the embedded section bytes
//    (`ZMachO::Sign` fills the Info hash from the section even
//    though the bundle path passes none), so a guest main
//    executable with that section differs byte-for-byte if slot 1
//    is left zero.
//  - `execSegFlags` is 0, `execSegBase` is 0 and `execSegLimit`
//    is the `__TEXT` segment's vmsize.
//  - The superblob carries 16 bytes of tail padding, counted in
//    the `LC_CODE_SIGNATURE` data size.
//  - The CodeDirectory team is the signing certificate's subject
//    OU, gated against the host profile's team before signing.
//  - The designated requirement is ZSign's form (subject CN,
//    matchEqual, intermediate-extension clause), code pages are
//    4096 bytes, the CodeDirectory version is pinned to
//    0x20400, and the CMS SignerInfo signature algorithm is
//    rsaEncryption. A stale embedded.mobileprovision /
//    _CodeSignature in the guest is removed before signing.
//    The one deliberate divergence from ZSign: a single SHA-256
//    primary CodeDirectory instead of SHA-1 primary + SHA-256
//    alternate (slot 0x1000). The CMS CodeSignKit emits
//    (messageDigest, CDHashes, CDHashes2) is self-consistent
//    for the SHA-256 primary; bolting on an alternate CD
//    without rewriting those attributes would make the CMS
//    vouch for the wrong directory.
//
//  The sideload path (`AppBundleSigner.signApp`) is intentionally
//  untouched; it keeps its entitled, profile-backed shape.
//

import Foundation
import CodeSignKit

/// Failures specific to guest signing, carrying the real reason so
/// the caller can surface it instead of a generic "certificate
/// invalid" after library validation fails.
public enum GuestSigningError: Error, LocalizedError, Sendable {
    /// The signing certificate has no organizational unit, so its
    /// team cannot be determined.
    case certificateTeamMissing
    /// The certificate team differs from the host provisioning
    /// profile team. Library validation compares the guest's team
    /// against the host process's team, so signing would produce a
    /// guest that can never load; fail before signing instead.
    case teamMismatch(certificateTeam: String, profileTeam: String)
    /// The host bundle identifier was not supplied, so the guest
    /// cannot be bare-signed under the host identity.
    case hostBundleIdentifierMissing
    /// The guest bundle or one of its Mach-O files cannot be signed.
    case invalidGuestBundle(cause: String)

    public var errorDescription: String? {
        switch self {
        case .certificateTeamMissing:
            return "The signing certificate has no team identifier (subject OU)."
        case .teamMismatch(let certificateTeam, let profileTeam):
            return "Certificate team \(certificateTeam) does not match host profile team \(profileTeam); the guest would fail library validation."
        case .hostBundleIdentifierMissing:
            return "The host bundle identifier is missing; the guest cannot be signed under the host identity."
        case .invalidGuestBundle(let cause):
            return "The guest app is invalid: \(cause)"
        }
    }
}

/// Signature blobs whose exact encoding library validation depends
/// on, built here instead of taken from CodeSignKit: its
/// requirements compiler stores the designated requirement under
/// entry type 1 (`kSecHostRequirementType`, evaluated against the
/// host process) instead of 3 (`kSecDesignatedRequirementType`).
public enum GuestSignatureBlobs {

    /// Requirements superblob holding one designated requirement
    /// (entry type 3, `kSecDesignatedRequirementType`), byte-for-byte
    /// the shape ZSign's `SlotBuildRequirements` emits for a guest:
    /// `identifier "<id>" and anchor apple generic and
    /// certificate leaf[subject.CN] = "<subject CN>" and
    /// certificate 1[field.1.2.840.113635.100.6.2.1] exists`.
    ///
    /// The match suffix matters: `matchEqual` is 1, `matchExists`
    /// is 0 and takes no value. Encoding an equality test with
    /// suffix 0 followed by the compared string leaves the string
    /// bytes to be parsed as further opcodes, so the requirement
    /// blob is malformed and AMFI rejects the signature at
    /// `F_ADDFILESIGS_RETURN` with EPERM even though every other
    /// field (identifier, team, slots, CMS) looks right. That was
    /// the 1.0 (15) guest failure: the previous blob wrote
    /// `subject.OU` with match suffix 0.
    public static func designatedRequirements(
        identifier: String, subjectCommonName: String
    ) -> Data {
        designatedRequirements(
            identifier: identifier,
            certificateField: "subject.CN",
            certificateFieldValue: subjectCommonName
        )
    }

    /// Same designated requirement keyed on the team instead of
    /// the subject CN (`certificate leaf[subject.OU] = "<team>"`,
    /// the form Xcode emits), for a certificate whose subject has
    /// no CN. Still `matchEqual` (1) plus the intermediate
    /// extension-exists clause; never the malformed suffix-0 form.
    public static func designatedRequirements(
        identifier: String, teamIdentifier: String
    ) -> Data {
        designatedRequirements(
            identifier: identifier,
            certificateField: "subject.OU",
            certificateFieldValue: teamIdentifier
        )
    }

    private static func designatedRequirements(
        identifier: String,
        certificateField: String,
        certificateFieldValue: String
    ) -> Data {
        func countedData(_ bytes: Data) -> Data {
            var data = Data()
            data.writeUInt32BigEndian(UInt32(bytes.count))
            data += bytes
            let pad = (4 - (bytes.count % 4)) % 4
            if pad > 0 { data += Data(repeating: 0, count: pad) }
            return data
        }
        func countedString(_ string: String) -> Data {
            countedData(Data(string.utf8))
        }
        func op(_ opcode: UInt32, _ payload: Data = Data()) -> Data {
            var data = Data()
            data.writeUInt32BigEndian(opcode)
            data += payload
            return data
        }

        // opIdent = 2, opAppleGenericAnchor = 15,
        // opCertField = 11, opCertGeneric = 14, opAnd = 6.
        // RequirementMatch: matchExists = 0, matchEqual = 1.
        let ident = op(2, countedString(identifier))
        let anchor = op(15)
        var certFieldPayload = Data()
        certFieldPayload.writeUInt32BigEndian(0) // leaf certificate slot
        certFieldPayload += countedString(certificateField)
        certFieldPayload.writeUInt32BigEndian(1) // matchEqual
        certFieldPayload += countedString(certificateFieldValue)
        let certField = op(11, certFieldPayload)
        // certificate 1[field.1.2.840.113635.100.6.2.1] exists:
        // the WWDR intermediate's marker extension, as ZSign and
        // Xcode both emit it. The OID is stored as its DER content
        // bytes (no tag/length), counted and 4-byte padded.
        var certGenericPayload = Data()
        certGenericPayload.writeUInt32BigEndian(1) // intermediate slot
        certGenericPayload += countedData(Data([
            0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63, 0x64, 0x06, 0x02, 0x01,
        ]))
        certGenericPayload.writeUInt32BigEndian(0) // matchExists
        let certGeneric = op(14, certGenericPayload)
        let expression = op(
            6, ident + op(6, anchor + op(6, certField + certGeneric))
        )

        var requirement = Data()
        requirement.writeUInt32BigEndian(CodeSigningConstants.CSMAGIC_REQUIREMENT)
        requirement.writeUInt32BigEndian(UInt32(12 + expression.count))
        requirement.writeUInt32BigEndian(1) // exprForm
        requirement += expression

        var superBlob = Data()
        superBlob.writeUInt32BigEndian(CodeSigningConstants.CSMAGIC_REQUIREMENTS)
        superBlob.writeUInt32BigEndian(UInt32(20 + requirement.count))
        superBlob.writeUInt32BigEndian(1) // count
        superBlob.writeUInt32BigEndian(3) // kSecDesignatedRequirementType
        superBlob.writeUInt32BigEndian(20) // offset
        superBlob += requirement
        return superBlob
    }

    /// Rewrite a CMS blob's SignerInfo `signatureAlgorithm` from
    /// `sha256WithRSAEncryption` (1.2.840.113549.1.1.11), which
    /// CodeSignKit's `CMSSigner` emits, to `rsaEncryption`
    /// (1.2.840.113549.1.1.1), which OpenSSL's `CMS_sign` (ZSign)
    /// and Apple's `codesign` emit. CMS separates the digest
    /// algorithm from the signature algorithm, so the latter is
    /// the bare RSA OID; the combined OID is the X.509 form and
    /// is not what AMFI's CMS parser is fed by any reference
    /// signer. The two OIDs have identical DER length, the
    /// signed attributes (and therefore the RSA signature over
    /// them) do not cover this field, and only the SignerInfo
    /// occurrence is touched — the certificates in the chain
    /// keep their own `sha256WithRSAEncryption` algorithm.
    /// Unparseable input (e.g. a test double's fixed blob) is
    /// returned unchanged.
    public static func normalizingCMSSignatureAlgorithm(_ cmsBlob: Data) -> Data {
        var bytes = [UInt8](cmsBlob)
        // Blob wrapper: magic + length, then ContentInfo.
        guard bytes.count > 8,
              Array(bytes[0..<4]) == [0xFA, 0xDE, 0x0B, 0x01]
        else { return cmsBlob }
        // ContentInfo ::= SEQUENCE { OID signedData, [0] SignedData }
        guard let contentInfo = GuestSignatureInspector.derElement(bytes, at: 8),
              contentInfo.tag == 0x30,
              let signedDataWrapper = GuestSignatureInspector.derChildren(
                  bytes, of: contentInfo
              ).last,
              signedDataWrapper.tag == 0xA0,
              let signedData = GuestSignatureInspector.derChildren(
                  bytes, of: signedDataWrapper
              ).first,
              signedData.tag == 0x30
        else { return cmsBlob }
        // SignedData ::= SEQUENCE { version, digestAlgorithms,
        // encapContentInfo, [0] certificates OPTIONAL,
        // signerInfos SET OF SignerInfo }
        let signedDataChildren = GuestSignatureInspector.derChildren(
            bytes, of: signedData
        )
        guard let signerInfos = signedDataChildren.last,
              signerInfos.tag == 0x31,
              let signerInfo = GuestSignatureInspector.derChildren(
                  bytes, of: signerInfos
              ).first,
              signerInfo.tag == 0x30
        else { return cmsBlob }
        // SignerInfo ::= SEQUENCE { version, sid, digestAlgorithm,
        // [0] signedAttrs OPTIONAL, signatureAlgorithm, signature }
        let signerInfoChildren = GuestSignatureInspector.derChildren(
            bytes, of: signerInfo
        )
        let signatureAlgorithmIndex = signerInfoChildren.firstIndex {
            $0.tag == 0xA0
        }.map { $0 + 1 } ?? 3
        guard signerInfoChildren.indices.contains(signatureAlgorithmIndex)
        else { return cmsBlob }
        let signatureAlgorithm = signerInfoChildren[signatureAlgorithmIndex]
        guard signatureAlgorithm.tag == 0x30,
              let oid = GuestSignatureInspector.derChildren(
                  bytes, of: signatureAlgorithm
              ).first,
              oid.tag == 0x06,
              Array(bytes[oid.contentStart..<oid.contentEnd])
                  == [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]
        else { return cmsBlob }
        bytes[oid.contentEnd - 1] = 0x01 // ...1.1.11 -> ...1.1.1
        return Data(bytes)
    }
}

/// Signs a guest `.app` bundle in place with the active certificate,
/// bare-signed under the host identity (see file header). The host
/// provisioning profile is used only for the team gate; nothing
/// from it is written into the guest.
public struct GuestBundleSigner: Sendable {
    public let team: Team
    public let keyStore: KeyStore

    public init(team: Team, keyStore: KeyStore) {
        self.team = team
        self.keyStore = keyStore
    }

    /// Sign the guest bundle at `appURL`.
    ///
    /// - Parameters:
    ///   - hostBundleIdentifier: The host process's own bundle
    ///     identifier, exactly as reported (never stripped of any
    ///     re-signing suffix); it becomes the CodeDirectory
    ///     identifier of every Mach-O in the guest.
    ///   - hostProfile: The host app's provisioning profile, used
    ///     only to gate the certificate team against the host team.
    ///
    /// Nested bundles and loose Mach-O files are signed before the
    /// main bundle (deepest first); the main bundle is signed last.
    public func signGuestApp(
        at appURL: URL,
        hostBundleIdentifier: String,
        hostProfile: ProvisioningProfile,
        progress: Progress? = nil
    ) throws {
        guard !hostBundleIdentifier.isEmpty else {
            throw GuestSigningError.hostBundleIdentifierMissing
        }
        guard let appBundle = AppBundle(fileURL: appURL) else {
            throw GuestSigningError.invalidGuestBundle(
                cause: "Failed to parse AppBundle at \(appURL.path)"
            )
        }

        let context = try signingContext(hostProfile: hostProfile)
        let certificateTeam = context.certificateTeam
        let subjectCommonName = context.subjectCommonName
        let cmsSigner = context.cmsSigner

        let root = appBundle.fileURL.resolvingSymlinksInPath()
        let nestedItems = try collectNestedItems(in: root)
        // A guest fresh from an IPA (or previously signed by the
        // entitled path) still carries its own
        // embedded.mobileprovision and _CodeSignature/CodeResources.
        // Bare signing seals neither; leaving them behind makes
        // the bundle claim a profile and a resource seal the new
        // signature does not back. Remove them before signing,
        // in the main bundle and every nested bundle.
        removeStaleSigningArtifacts(in: [root] + nestedItems)
        for item in nestedItems {
            try signItem(
                at: item,
                isMainBundle: false,
                hostBundleIdentifier: hostBundleIdentifier,
                certificateTeam: certificateTeam,
                subjectCommonName: subjectCommonName,
                cmsSigner: cmsSigner
            )
            progress?.completedUnitCount += 1
        }
        try signItem(
            at: root,
            isMainBundle: true,
            hostBundleIdentifier: hostBundleIdentifier,
            certificateTeam: certificateTeam,
            subjectCommonName: subjectCommonName,
            cmsSigner: cmsSigner
        )
        progress?.completedUnitCount += 1
    }

    /// Sign loose Mach-O files (tweak `.dylib` / `.framework`
    /// executables) with the same bare shape as a guest: host
    /// bundle identifier as the CodeDirectory identifier, no
    /// entitlements, certificate team gated against the host
    /// profile team. These files load into the host/guest process
    /// under library validation, so the entitled CodeSignKit shape
    /// (whose requirements compiler stores the designated
    /// requirement under the host-requirement entry type, see
    /// `GuestSignatureBlobs`) is rejected by AMFI even though
    /// signing itself reports success — the file then checks as
    /// unsigned forever. Directory items sign their executable.
    public func signLooseFiles(
        at fileURLs: [URL],
        hostBundleIdentifier: String,
        hostProfile: ProvisioningProfile,
        progress: Progress? = nil
    ) throws {
        guard !hostBundleIdentifier.isEmpty else {
            throw GuestSigningError.hostBundleIdentifierMissing
        }
        let context = try signingContext(hostProfile: hostProfile)
        for fileURL in fileURLs {
            // Never report success for an item nothing was signed
            // in: a non-Mach-O file (or a bundle with no Mach-O
            // executable) fails here with its name instead of
            // silently passing through `signItem`.
            let isDirectory = (try? fileURL.resourceValues(
                forKeys: [.isDirectoryKey]
            ))?.isDirectory == true
            let signableURL = isDirectory
                ? MachOParser.findExecutable(at: fileURL)
                : fileURL
            guard let signableURL,
                  MachOParser.isMachOBinary(at: signableURL)
            else {
                throw GuestSigningError.invalidGuestBundle(
                    cause: "\(fileURL.lastPathComponent) is not a Mach-O file"
                )
            }
            try signItem(
                at: fileURL,
                isMainBundle: false,
                hostBundleIdentifier: hostBundleIdentifier,
                certificateTeam: context.certificateTeam,
                subjectCommonName: context.subjectCommonName,
                cmsSigner: context.cmsSigner
            )
            progress?.completedUnitCount += 1
        }
    }

    /// Certificate team / subject CN / CMS signer for bare
    /// signing, with the team gated against the host profile.
    ///
    /// The CodeDirectory team is the certificate's OU; library
    /// validation compares it with the host process's team, which
    /// is the host profile's team. A mismatch can never load, so
    /// report it as itself instead of signing anyway and
    /// surfacing a generic validation failure at launch. OU/CN
    /// are read from the certificate DER with tag-aware string
    /// decoding first: the model parser decodes the raw value
    /// bytes as UTF-8 regardless of the ASN.1 string tag, so a
    /// BMPString/T61String subject (possible on a newly issued
    /// certificate) would garble the CN written into the
    /// designated requirement and AMFI would reject the signature
    /// at F_ADDFILESIGS_RETURN even though the certificate itself
    /// is fine.
    private func signingContext(
        hostProfile: ProvisioningProfile
    ) throws -> (
        certificateTeam: String,
        subjectCommonName: String?,
        cmsSigner: CMSSigner
    ) {
        let certificateDER = keyStore.certificate.rawDER
        guard let certificateTeam = GuestSignatureInspector
                .subjectOrganizationalUnit(certificateDER: certificateDER)
                ?? keyStore.certificate.organizationalUnit,
              !certificateTeam.isEmpty
        else {
            throw GuestSigningError.certificateTeamMissing
        }
        guard certificateTeam == hostProfile.teamIdentifier else {
            throw GuestSigningError.teamMismatch(
                certificateTeam: certificateTeam,
                profileTeam: hostProfile.teamIdentifier
            )
        }
        // The designated requirement names the leaf certificate
        // the way ZSign's does (subject CN); a CN-less subject
        // falls back to the team form. See GuestSignatureBlobs.
        let subjectCommonName = (
            GuestSignatureInspector.subjectCommonName(
                certificateDER: certificateDER
            ) ?? keyStore.certificate.commonName
        ).flatMap { $0.isEmpty ? nil : $0 }
        let cmsSigner = CMSSigner(
            p12Data: try keyStore.exportP12(), password: ""
        )
        return (certificateTeam, subjectCommonName, cmsSigner)
    }

    /// Remove a stale `embedded.mobileprovision` and
    /// `_CodeSignature` directory from each bundle directory in
    /// `items` (loose files are skipped). Best-effort per item:
    /// a removal failure surfaces later as a signing/validation
    /// failure with its own evidence, not masked here.
    private func removeStaleSigningArtifacts(in items: [URL]) {
        let fileManager = FileManager.default
        for item in items {
            let isDirectory = (try? item.resourceValues(
                forKeys: [.isDirectoryKey]
            ))?.isDirectory == true
            guard isDirectory else { continue }
            for name in ["embedded.mobileprovision", "_CodeSignature"] {
                let artifact = item.appendingPathComponent(name)
                if fileManager.fileExists(atPath: artifact.path) {
                    try? fileManager.removeItem(at: artifact)
                }
            }
        }
    }

    // MARK: - Item collection

    private static let bundleExtensions: Set<String> = [
        "app", "appex", "framework", "bundle", "xpc", "xctest",
        "octest", "systemextension", "plugin",
    ]

    /// Nested bundles and loose Mach-O files under the guest,
    /// deepest first. A bundle's own executable is signed as part
    /// of that bundle, not again as a loose file.
    private func collectNestedItems(in root: URL) throws -> [URL] {
        let fileManager = FileManager.default
        let mainExecutable = MachOParser.findExecutable(at: root)?.resolvingSymlinksInPath()
        var bundles: [URL] = []
        var looseFiles: [URL] = []

        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            throw GuestSigningError.invalidGuestBundle(
                cause: "Failed to enumerate guest bundle at \(root.path)"
            )
        }
        for case let fileURL as URL in enumerator {
            let resolved = fileURL.resolvingSymlinksInPath()
            if resolved == root { continue }
            let isDirectory = (try? resolved.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isDirectory {
                if Self.bundleExtensions.contains(resolved.pathExtension.lowercased()) {
                    bundles.append(resolved)
                }
            } else if resolved != mainExecutable && MachOParser.isMachOBinary(at: resolved) {
                looseFiles.append(resolved)
            }
        }

        let bundleExecutables = Set(
            bundles.compactMap { MachOParser.findExecutable(at: $0)?.resolvingSymlinksInPath() }
        )
        var seen = Set<String>()
        let items = (bundles + looseFiles.filter { !bundleExecutables.contains($0) })
            .filter { seen.insert($0.path).inserted }
        return items.sorted { $0.pathComponents.count > $1.pathComponents.count }
    }

    // MARK: - Item signing

    private func signItem(
        at url: URL,
        isMainBundle: Bool,
        hostBundleIdentifier: String,
        certificateTeam: String,
        subjectCommonName: String?,
        cmsSigner: CMSSigner
    ) throws {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        guard isDirectory else {
            // Loose Mach-O (dylib / helper): bare-signed under the
            // host identity like every other guest Mach-O. Write
            // through the resolved path so a symlinked file keeps
            // its link structure instead of being replaced by a
            // regular file.
            let resolvedURL = url.resolvingSymlinksInPath()
            let signed = try GuestMachOSigner.sign(
                binaryData: try Data(contentsOf: resolvedURL),
                identifier: hostBundleIdentifier,
                teamIdentifier: certificateTeam,
                subjectCommonName: subjectCommonName,
                cmsSigner: cmsSigner
            )
            try writeSigned(signed, to: resolvedURL)
            return
        }

        guard let foundExecutableURL = MachOParser.findExecutable(at: url),
              MachOParser.isMachOBinary(at: foundExecutableURL)
        else {
            // Pure resource bundle: nothing to sign.
            if isMainBundle {
                throw GuestSigningError.invalidGuestBundle(
                    cause: "Guest main executable not found in \(url.path)"
                )
            }
            return
        }

        // Framework executables are commonly reached through
        // `Versions/Current` symlinks; resolve before the atomic
        // write so the link structure survives signing.
        let executableURL = foundExecutableURL.resolvingSymlinksInPath()
        let signed = try GuestMachOSigner.sign(
            binaryData: try Data(contentsOf: executableURL),
            identifier: hostBundleIdentifier,
            teamIdentifier: certificateTeam,
            subjectCommonName: subjectCommonName,
            cmsSigner: cmsSigner
        )
        try writeSigned(signed, to: executableURL)
    }

    /// Replace a Mach-O with its signed form. The atomic write
    /// lands on a fresh inode, which is the kernel
    /// signature-cache invalidation ZSign gets from its
    /// copy/remove/rename `refreshFile` dance; writing in place
    /// would keep the vnode the kernel may already have a
    /// signature verdict cached for. Permissions are preserved
    /// from the original file (with the owner-execute bit
    /// ensured) instead of flattened to 0755, so a 0644 dylib
    /// stays 0644 and an executable stays executable. Extended
    /// attributes do not survive the atomic replace; guest
    /// Mach-Os carry no signing-relevant xattrs (the signature
    /// is embedded, not an xattr), and dropping a stale
    /// `com.apple.cs.*` cache attribute is desirable.
    private func writeSigned(_ signed: Data, to url: URL) throws {
        let originalPermissions = (try? FileManager.default
            .attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?
            .intValue ?? 0o755
        try signed.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: originalPermissions | 0o100],
            ofItemAtPath: url.path
        )
    }
}

/// Bare Mach-O signing for guest binaries: CodeDirectory,
/// designated requirements and CMS only, `execSegFlags` 0, and 16
/// bytes of superblob tail padding counted in the signature size.
public enum GuestMachOSigner {

    /// Sign one Mach-O (thin or fat) with a CMS signer closure.
    /// The closure receives the CodeDirectory bytes and returns
    /// the CMS blob; production passes `CMSSigner`, tests pass a
    /// fixed blob so the produced structure can be asserted
    /// without a real certificate.
    public static func sign(
        binaryData: Data,
        identifier: String,
        teamIdentifier: String,
        subjectCommonName: String? = nil,
        cmsSign: (Data) throws -> Data
    ) throws -> Data {
        guard binaryData.count >= 4 else {
            throw GuestSigningError.invalidGuestBundle(cause: "Mach-O binary too short")
        }
        let magic = binaryData.readUInt32(at: 0)
        if magic == CodeSigningConstants.FAT_MAGIC || magic == CodeSigningConstants.FAT_CIGAM
            || magic == CodeSigningConstants.FAT_MAGIC_64 || magic == CodeSigningConstants.FAT_CIGAM_64 {
            return try signFat(
                binaryData: binaryData, identifier: identifier,
                teamIdentifier: teamIdentifier,
                subjectCommonName: subjectCommonName, cmsSign: cmsSign
            )
        }
        guard magic == CodeSigningConstants.MH_MAGIC_64 || magic == CodeSigningConstants.MH_CIGAM_64
            || magic == CodeSigningConstants.MH_MAGIC || magic == CodeSigningConstants.MH_CIGAM
        else {
            throw GuestSigningError.invalidGuestBundle(
                cause: "Unrecognized Mach-O magic \(String(format: "0x%08X", magic))"
            )
        }
        return try signThin(
            sliceData: binaryData, identifier: identifier,
            teamIdentifier: teamIdentifier,
            subjectCommonName: subjectCommonName, cmsSign: cmsSign
        )
    }

    static func sign(
        binaryData: Data,
        identifier: String,
        teamIdentifier: String,
        subjectCommonName: String?,
        cmsSigner: CMSSigner
    ) throws -> Data {
        try sign(
            binaryData: binaryData, identifier: identifier,
            teamIdentifier: teamIdentifier,
            subjectCommonName: subjectCommonName,
            cmsSign: { try cmsSigner.sign(codeDirectoryData: $0) }
        )
    }

    private static func signFat(
        binaryData: Data,
        identifier: String,
        teamIdentifier: String,
        subjectCommonName: String?,
        cmsSign: (Data) throws -> Data
    ) throws -> Data {
        let magic = binaryData.readUInt32(at: 0)
        let swap = magic == CodeSigningConstants.FAT_CIGAM || magic == CodeSigningConstants.FAT_CIGAM_64
        let is64 = magic == CodeSigningConstants.FAT_MAGIC_64 || magic == CodeSigningConstants.FAT_CIGAM_64
        let archHeaderSize = is64 ? 32 : 20
        guard binaryData.count >= 8 else {
            throw GuestSigningError.invalidGuestBundle(cause: "FAT header too short")
        }
        let count = Int(swap ? binaryData.readUInt32(at: 4).byteSwapped : binaryData.readUInt32(at: 4))

        struct Slice {
            var header: Data
            var data: Data
            var alignment: Int
        }
        var slices: [Slice] = []
        var runningOffset = 8 + count * archHeaderSize
        for index in 0..<count {
            let offset = 8 + index * archHeaderSize
            guard offset + archHeaderSize <= binaryData.count else {
                throw GuestSigningError.invalidGuestBundle(cause: "FAT slice header out of bounds")
            }
            let sliceOffset: Int
            let sliceSize: Int
            let alignPower: UInt32
            if is64 {
                sliceOffset = Int(swap ? binaryData.readUInt64(at: offset + 8).byteSwapped
                                       : binaryData.readUInt64(at: offset + 8))
                sliceSize = Int(swap ? binaryData.readUInt64(at: offset + 16).byteSwapped
                                     : binaryData.readUInt64(at: offset + 16))
                alignPower = swap ? binaryData.readUInt32(at: offset + 24).byteSwapped
                                  : binaryData.readUInt32(at: offset + 24)
            } else {
                sliceOffset = Int(swap ? binaryData.readUInt32(at: offset + 8).byteSwapped
                                       : binaryData.readUInt32(at: offset + 8))
                sliceSize = Int(swap ? binaryData.readUInt32(at: offset + 12).byteSwapped
                                     : binaryData.readUInt32(at: offset + 12))
                alignPower = swap ? binaryData.readUInt32(at: offset + 16).byteSwapped
                                  : binaryData.readUInt32(at: offset + 16)
            }
            guard sliceOffset + sliceSize <= binaryData.count else {
                throw GuestSigningError.invalidGuestBundle(cause: "FAT slice out of bounds")
            }
            let signed = try signThin(
                sliceData: binaryData.subdata(in: sliceOffset..<sliceOffset + sliceSize),
                identifier: identifier, teamIdentifier: teamIdentifier,
                subjectCommonName: subjectCommonName, cmsSign: cmsSign
            )
            let alignment = 1 << Int(alignPower)
            if runningOffset % alignment != 0 {
                runningOffset += alignment - runningOffset % alignment
            }
            var header = binaryData.subdata(in: offset..<offset + archHeaderSize)
            if is64 {
                header.writeUInt64(swap ? UInt64(runningOffset).byteSwapped : UInt64(runningOffset), at: 8)
                header.writeUInt64(swap ? UInt64(signed.count).byteSwapped : UInt64(signed.count), at: 16)
            } else {
                header.writeUInt32(swap ? UInt32(runningOffset).byteSwapped : UInt32(runningOffset), at: 8)
                header.writeUInt32(swap ? UInt32(signed.count).byteSwapped : UInt32(signed.count), at: 12)
            }
            slices.append(Slice(header: header, data: signed, alignment: alignment))
            runningOffset += signed.count
        }

        var result = Data()
        result += binaryData.subdata(in: 0..<8)
        for slice in slices { result += slice.header }
        for slice in slices {
            if result.count % slice.alignment != 0 {
                result += Data(repeating: 0, count: slice.alignment - result.count % slice.alignment)
            }
            result += slice.data
        }
        return result
    }

    private static func signThin(
        sliceData: Data,
        identifier: String,
        teamIdentifier: String,
        subjectCommonName: String?,
        cmsSign: (Data) throws -> Data
    ) throws -> Data {
        guard sliceData.count >= 28 else {
            throw GuestSigningError.invalidGuestBundle(cause: "Mach-O slice too small")
        }
        let magic = sliceData.readUInt32(at: 0)
        let swap = magic == CodeSigningConstants.MH_CIGAM || magic == CodeSigningConstants.MH_CIGAM_64
        let is64 = magic == CodeSigningConstants.MH_MAGIC_64 || magic == CodeSigningConstants.MH_CIGAM_64
        let headerSize = is64 ? 32 : 28
        func u32(_ offset: Int) -> UInt32 {
            swap ? sliceData.readUInt32(at: offset).byteSwapped : sliceData.readUInt32(at: offset)
        }
        let commandCount = Int(u32(16))
        let commandsSize = Int(u32(20))
        // 4096-byte code pages, as ZSign (pageSize = 12
        // unconditionally) and codesign both emit, including on
        // arm64 where the kernel page is 16 KiB. Hashing at
        // 16 KiB is self-consistent but is not the shape any
        // reference signer produces for a guest.
        let pageSizeShift: UInt8 = 12

        var linkeditOffset: Int?
        var linkeditFileOffset: UInt64 = 0
        var linkeditFileSize: UInt64 = 0
        var linkeditVMSize: UInt64 = 0
        var textVMSize: UInt64 = 0
        var signatureCommandOffset: Int?
        var signatureDataOffset: UInt32 = 0
        var signatureDataSize: UInt32 = 0
        var infoPlistSectionData: Data?

        var cursor = headerSize
        for _ in 0..<commandCount {
            guard cursor + 8 <= sliceData.count else { break }
            let command = u32(cursor)
            let commandSize = Int(u32(cursor + 4))
            guard commandSize >= 8 else { break }
            if command == CodeSigningConstants.LC_SEGMENT_64 || command == CodeSigningConstants.LC_SEGMENT {
                let nameData = sliceData.subdata(in: cursor + 8..<cursor + 24)
                let name = String(data: nameData.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
                let vmSize: UInt64
                let fileOffset: UInt64
                let fileSize: UInt64
                if command == CodeSigningConstants.LC_SEGMENT_64 {
                    vmSize = swap ? sliceData.readUInt64(at: cursor + 32).byteSwapped
                                  : sliceData.readUInt64(at: cursor + 32)
                    fileOffset = swap ? sliceData.readUInt64(at: cursor + 40).byteSwapped
                                      : sliceData.readUInt64(at: cursor + 40)
                    fileSize = swap ? sliceData.readUInt64(at: cursor + 48).byteSwapped
                                    : sliceData.readUInt64(at: cursor + 48)
                } else {
                    vmSize = UInt64(u32(cursor + 28))
                    fileOffset = UInt64(u32(cursor + 32))
                    fileSize = UInt64(u32(cursor + 36))
                }
                if name == "__TEXT" {
                    textVMSize = vmSize
                    // ZSign seals the embedded __info_plist
                    // section bytes in special slot 1 (see file
                    // header); capture them before any rewrite.
                    let sectionCount = Int(u32(
                        cursor + (command == CodeSigningConstants.LC_SEGMENT_64 ? 64 : 48)
                    ))
                    let sectionBase = cursor
                        + (command == CodeSigningConstants.LC_SEGMENT_64 ? 72 : 56)
                    let sectionSize = command == CodeSigningConstants.LC_SEGMENT_64 ? 80 : 68
                    for sectionIndex in 0..<sectionCount {
                        let section = sectionBase + sectionIndex * sectionSize
                        guard section + sectionSize <= sliceData.count else { break }
                        let sectionNameData = sliceData.subdata(
                            in: section..<section + 16
                        )
                        let sectionName = String(
                            data: sectionNameData.prefix(while: { $0 != 0 }),
                            encoding: .utf8
                        ) ?? ""
                        guard sectionName == "__info_plist" else { continue }
                        let contentSize: Int
                        let contentOffset: Int
                        if command == CodeSigningConstants.LC_SEGMENT_64 {
                            contentSize = Int(swap
                                ? sliceData.readUInt64(at: section + 40).byteSwapped
                                : sliceData.readUInt64(at: section + 40))
                            contentOffset = Int(u32(section + 48))
                        } else {
                            contentSize = Int(u32(section + 36))
                            contentOffset = Int(u32(section + 40))
                        }
                        if contentSize > 0, contentOffset >= 0,
                           contentOffset + contentSize <= sliceData.count {
                            infoPlistSectionData = sliceData.subdata(
                                in: contentOffset..<contentOffset + contentSize
                            )
                        }
                    }
                } else if name == "__LINKEDIT" {
                    linkeditOffset = cursor
                    linkeditFileOffset = fileOffset
                    linkeditFileSize = fileSize
                    linkeditVMSize = vmSize
                }
            } else if command == CodeSigningConstants.LC_CODE_SIGNATURE {
                signatureCommandOffset = cursor
                signatureDataOffset = u32(cursor + 8)
                signatureDataSize = u32(cursor + 12)
            }
            cursor += commandSize
        }

        guard let linkeditOffset else {
            throw GuestSigningError.invalidGuestBundle(cause: "Mach-O has no __LINKEDIT segment")
        }

        // ZSign signs in place at the existing LC_CODE_SIGNATURE
        // allocation: codeLimit is dataoff exactly, datasize and
        // the __LINKEDIT segment keep their original sizes when
        // the new superblob fits, and the file is not truncated.
        // Shrinking datasize/filesize and recomputing vmsize at
        // 4096 alignment (the previous shape) produced a
        // __LINKEDIT vmsize that is not a 16 KiB multiple on
        // arm64 and a file shorter than the original allocation —
        // neither is a shape ZSign or codesign emits. Preserve
        // the allocation as a floor; grow only when the new
        // superblob does not fit.
        let codeLimit: Int
        let signatureSizeFloor: Int
        if signatureCommandOffset != nil && signatureDataOffset > 0 {
            codeLimit = Int(signatureDataOffset)
            signatureSizeFloor = Int(signatureDataSize)
        } else {
            var limit = Int(linkeditFileOffset + linkeditFileSize)
            if limit % 16 != 0 { limit += 16 - limit % 16 }
            codeLimit = limit
            signatureSizeFloor = 0
        }

        let requirementsBlob = subjectCommonName.map {
            GuestSignatureBlobs.designatedRequirements(
                identifier: identifier, subjectCommonName: $0
            )
        } ?? GuestSignatureBlobs.designatedRequirements(
            identifier: identifier, teamIdentifier: teamIdentifier
        )

        // The signature size feeds back into page 0 (LC_CODE_SIGNATURE
        // and __LINKEDIT), which is hashed into the CodeDirectory.
        // Build with an assumed size until it is stable; the CMS
        // size does not depend on the CodeDirectory contents, so
        // this converges on the second pass.
        var assumedSignatureSize = 0
        for _ in 0..<3 {
            var binary = sliceData.subdata(in: 0..<min(codeLimit, sliceData.count))
            if binary.count < codeLimit {
                binary += Data(repeating: 0, count: codeLimit - binary.count)
            }

            let newLinkeditFileSize = UInt64(codeLimit) - linkeditFileOffset
                + UInt64(assumedSignatureSize)
            // Keep the original vmsize (a 16 KiB multiple on
            // arm64) unless the grown filesize needs more room.
            let alignedFileSize = ((newLinkeditFileSize + 16383) / 16384) * 16384
            let newLinkeditVMSize = max(linkeditVMSize, alignedFileSize)
            if is64 {
                binary.writeUInt64(
                    swap ? newLinkeditVMSize.byteSwapped : newLinkeditVMSize,
                    at: linkeditOffset + 32
                )
                binary.writeUInt64(
                    swap ? newLinkeditFileSize.byteSwapped : newLinkeditFileSize,
                    at: linkeditOffset + 48
                )
            } else {
                binary.writeUInt32(
                    swap ? UInt32(newLinkeditVMSize).byteSwapped : UInt32(newLinkeditVMSize),
                    at: linkeditOffset + 28
                )
                binary.writeUInt32(
                    swap ? UInt32(newLinkeditFileSize).byteSwapped : UInt32(newLinkeditFileSize),
                    at: linkeditOffset + 36
                )
            }

            if let signatureCommandOffset {
                binary.writeUInt32(
                    swap ? UInt32(codeLimit).byteSwapped : UInt32(codeLimit),
                    at: signatureCommandOffset + 8
                )
                binary.writeUInt32(
                    swap ? UInt32(assumedSignatureSize).byteSwapped : UInt32(assumedSignatureSize),
                    at: signatureCommandOffset + 12
                )
            } else {
                let insertPosition = headerSize + commandsSize
                guard insertPosition + 16 <= codeLimit else {
                    throw GuestSigningError.invalidGuestBundle(
                        cause: "No room for LC_CODE_SIGNATURE in Mach-O header"
                    )
                }
                var command = Data(count: 16)
                command.writeUInt32(
                    swap ? CodeSigningConstants.LC_CODE_SIGNATURE.byteSwapped
                         : CodeSigningConstants.LC_CODE_SIGNATURE, at: 0
                )
                command.writeUInt32(swap ? UInt32(16).byteSwapped : 16, at: 4)
                command.writeUInt32(
                    swap ? UInt32(codeLimit).byteSwapped : UInt32(codeLimit), at: 8
                )
                command.writeUInt32(
                    swap ? UInt32(assumedSignatureSize).byteSwapped : UInt32(assumedSignatureSize),
                    at: 12
                )
                binary.replaceSubrange(insertPosition..<insertPosition + 16, with: command)
                binary.writeUInt32(
                    swap ? UInt32(commandCount + 1).byteSwapped : UInt32(commandCount + 1), at: 16
                )
                binary.writeUInt32(
                    swap ? UInt32(commandsSize + 16).byteSwapped : UInt32(commandsSize + 16), at: 20
                )
            }

            let codeDirectory = CodeDirectoryBuilder(
                binaryData: binary,
                codeLimit: codeLimit,
                bundleIdentifier: identifier,
                teamIdentifier: teamIdentifier,
                flags: 0,
                hashType: CodeSigningConstants.CS_HASHTYPE_SHA256,
                pageSizeShift: pageSizeShift,
                execSegBase: 0,
                execSegLimit: textVMSize,
                execSegFlags: 0
            )
            // Special slots: requirements, plus the embedded
            // __info_plist section hash when present (ZSign
            // shape). No resource directory or entitlements slot
            // is sealed.
            if let infoPlistSectionData {
                codeDirectory.setSpecialSlot(
                    CodeSigningConstants.CSSLOT_INFOSLOT,
                    data: infoPlistSectionData
                )
            }
            codeDirectory.setSpecialSlot(
                CodeSigningConstants.CSSLOT_REQUIREMENTS, data: requirementsBlob
            )
            var codeDirectoryData = codeDirectory.build()
            // The builder's header layout is exactly the
            // 0x20400 layout (88 bytes through execSegFlags, no
            // runtime/linkage fields); pin the version field to
            // 0x20400 like ZSign instead of trusting the
            // builder's supported-version constant to match its
            // own layout. A version claiming fields the header
            // does not contain makes AMFI read the identifier
            // string as linkage data.
            codeDirectoryData.replaceSubrange(
                8..<12, with: Data([0x00, 0x02, 0x04, 0x00])
            )

            let superBlob = SuperBlobBuilder()
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_CODEDIRECTORY, data: codeDirectoryData
            )
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_REQUIREMENTS, data: requirementsBlob
            )
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_SIGNATURESLOT,
                data: GuestSignatureBlobs.normalizingCMSSignatureAlgorithm(
                    try cmsSign(codeDirectoryData)
                )
            )
            // 16 bytes of tail padding, counted in the signature
            // size written to LC_CODE_SIGNATURE / __LINKEDIT;
            // beyond that, zero-fill up to the original
            // allocation when it was larger (ZSign in-place
            // shape: datasize keeps the allocated size).
            var superBlobData = superBlob.build()
                + Data(repeating: 0, count: 16)
            if superBlobData.count < signatureSizeFloor {
                superBlobData += Data(
                    repeating: 0,
                    count: signatureSizeFloor - superBlobData.count
                )
            }

            if superBlobData.count == assumedSignatureSize {
                return binary + superBlobData
            }
            assumedSignatureSize = superBlobData.count
        }
        throw GuestSigningError.invalidGuestBundle(
            cause: "Signature size did not stabilize for \(identifier)"
        )
    }
}

/// One certificate in a CMS signature's chain, for diagnostics:
/// subject and issuer common names only, no certificate bytes.
public struct GuestCMSCertificateInfo: Sendable, Equatable {
    public let subjectCommonName: String?
    public let issuerCommonName: String?
    /// Subject / issuer organizational unit. The WWDR
    /// intermediate's CN is identical across generations; its
    /// OU distinguishes them (G3 carries OU "G3"), which is how
    /// a chain built with the wrong intermediate is spotted.
    public let subjectOrganizationalUnit: String?
    public let issuerOrganizationalUnit: String?

    public init(
        subjectCommonName: String?,
        issuerCommonName: String?,
        subjectOrganizationalUnit: String? = nil,
        issuerOrganizationalUnit: String? = nil
    ) {
        self.subjectCommonName = subjectCommonName
        self.issuerCommonName = issuerCommonName
        self.subjectOrganizationalUnit = subjectOrganizationalUnit
        self.issuerOrganizationalUnit = issuerOrganizationalUnit
    }
}

/// Structural summary of a Mach-O code signature, for the guest
/// signing self-check (diagnostics page / log). Identifiers and
/// slot numbers only; no certificate bytes.
public struct GuestSignatureStructure: Sendable, Equatable {
    /// Superblob entry types in stored order
    /// (0 = CodeDirectory, 2 = requirements, 5 = entitlements,
    /// 7 = DER entitlements, 0x10000 = CMS).
    public let superBlobTypes: [UInt32]
    /// CodeDirectory identifier.
    public let identifier: String?
    /// CodeDirectory team identifier.
    public let teamIdentifier: String?
    /// CodeDirectory flags.
    public let flags: UInt32
    /// CodeDirectory execSegBase / execSegLimit / execSegFlags.
    public let execSegBase: UInt64
    public let execSegLimit: UInt64
    public let execSegFlags: UInt64
    /// Special slots carrying a non-zero hash, ascending.
    public let specialSlots: [Int]
    /// `application-identifier` from the entitlements blob;
    /// nil when the signature carries no entitlements.
    public let entitlementsApplicationIdentifier: String?
    /// `com.apple.security.application-groups` from the
    /// entitlements blob; nil when there is no parseable
    /// entitlements blob, empty when the blob carries no
    /// such key. Lets the signing layer verify the host's
    /// app group actually landed in the signature instead
    /// of only in the provisioning profile.
    public let entitlementsApplicationGroups: [String]?
    /// Whether a non-empty CMS blob is present.
    public let hasCMS: Bool
    /// CodeDirectory version (0x20400 for the guest shape).
    public let codeDirectoryVersion: UInt32
    /// CodeDirectory hash type (1 = SHA-1, 2 = SHA-256).
    public let hashType: UInt8
    /// CodeDirectory page size shift (12 = 4096-byte pages).
    public let pageSizeShift: UInt8
    /// Certificates embedded in the CMS SignedData, in stored
    /// order (leaf, WWDR intermediate, Apple Root for a guest).
    /// Empty when there is no parseable CMS certificate set.
    public let cmsCertificates: [GuestCMSCertificateInfo]
    /// Designated requirement decompiled to text
    /// (`identifier "..." and anchor apple generic and ...`),
    /// nil when no parseable requirements blob is present.
    public let requirementsText: String?

    public init(
        superBlobTypes: [UInt32],
        identifier: String?,
        teamIdentifier: String?,
        flags: UInt32,
        execSegBase: UInt64,
        execSegLimit: UInt64,
        execSegFlags: UInt64,
        specialSlots: [Int],
        entitlementsApplicationIdentifier: String?,
        hasCMS: Bool,
        codeDirectoryVersion: UInt32 = 0,
        hashType: UInt8 = 0,
        pageSizeShift: UInt8 = 0,
        cmsCertificates: [GuestCMSCertificateInfo] = [],
        requirementsText: String? = nil,
        entitlementsApplicationGroups: [String]? = nil
    ) {
        self.superBlobTypes = superBlobTypes
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.flags = flags
        self.execSegBase = execSegBase
        self.execSegLimit = execSegLimit
        self.execSegFlags = execSegFlags
        self.specialSlots = specialSlots
        self.entitlementsApplicationIdentifier = entitlementsApplicationIdentifier
        self.hasCMS = hasCMS
        self.codeDirectoryVersion = codeDirectoryVersion
        self.hashType = hashType
        self.pageSizeShift = pageSizeShift
        self.cmsCertificates = cmsCertificates
        self.requirementsText = requirementsText
        self.entitlementsApplicationGroups =
            entitlementsApplicationGroups
    }
}

/// Read-only inspection of a Mach-O signature's structure. Parses
/// the first slice of a fat binary; returns nil when there is no
/// parseable `LC_CODE_SIGNATURE` superblob.
public enum GuestSignatureInspector {

    public static func inspect(binaryData: Data) -> GuestSignatureStructure? {
        let bytes = [UInt8](binaryData)
        guard bytes.count >= 4 else { return nil }
        // Fat magics are stored big-endian (0xCAFEBABE / 0xCAFEBABF);
        // the byte-swapped forms mark little-endian fat headers.
        if bytes[0] == 0xCA && bytes[1] == 0xFE && bytes[2] == 0xBA
            && (bytes[3] == 0xBE || bytes[3] == 0xBF) {
            return inspectFat(bytes: bytes, bigEndian: true, is64: bytes[3] == 0xBF)
        }
        if bytes[0] == 0xBE && bytes[1] == 0xBA && bytes[2] == 0xFE && bytes[3] == 0xCA {
            return inspectFat(bytes: bytes, bigEndian: false, is64: false)
        }
        if bytes[0] == 0xBF && bytes[1] == 0xBA && bytes[2] == 0xFE && bytes[3] == 0xCA {
            return inspectFat(bytes: bytes, bigEndian: false, is64: true)
        }
        return inspectThin(bytes: bytes, sliceOffset: 0, sliceSize: bytes.count)
    }

    /// Issuer common name of an X.509 certificate in DER form,
    /// parsed directly (the certificate model does not expose the
    /// issuer). Nil when the DER cannot be walked or has no CN.
    public static func issuerCommonName(certificateDER: Data) -> String? {
        certificateNameAttribute(
            certificateDER: certificateDER, isSubject: false,
            oidContent: [0x55, 0x04, 0x03]
        )
    }

    /// Subject organizational unit (the team identifier on an
    /// Apple development certificate) from the DER, with
    /// tag-aware string decoding.
    public static func subjectOrganizationalUnit(
        certificateDER: Data
    ) -> String? {
        certificateNameAttribute(
            certificateDER: certificateDER, isSubject: true,
            oidContent: [0x55, 0x04, 0x0B]
        )
    }

    /// Subject (isSubject) or issuer Name attribute: walk
    /// Certificate ::= SEQUENCE { tbsCertificate SEQUENCE {
    ///   [0] version OPTIONAL, serialNumber, signature, issuer,
    ///   validity, subject, ... } } to the requested Name.
    private static func certificateNameAttribute(
        certificateDER: Data, isSubject: Bool, oidContent: [UInt8]
    ) -> String? {
        let bytes = [UInt8](certificateDER)
        guard let certificate = derElement(bytes, at: 0), certificate.tag == 0x30,
              let tbs = derElement(bytes, at: certificate.contentStart),
              tbs.tag == 0x30
        else { return nil }
        // Field index (version excluded) of issuer / subject.
        let targetField = isSubject ? 5 : 3
        var cursor = tbs.contentStart
        var fieldsSeen = 0
        while cursor < tbs.contentEnd {
            guard let element = derElement(bytes, at: cursor) else { return nil }
            if fieldsSeen == 0 && element.tag == 0xA0 {
                cursor = element.end
                continue
            }
            fieldsSeen += 1
            if fieldsSeen == targetField {
                return attributeValue(
                    inName: element, bytes: bytes, oidContent: oidContent
                )
            }
            cursor = element.end
        }
        return nil
    }

    // MARK: - Fat / thin

    private static func inspectFat(bytes: [UInt8], bigEndian: Bool, is64: Bool) -> GuestSignatureStructure? {
        guard bytes.count >= 8 else { return nil }
        let count = Int(readUInt32(bytes, at: 4, bigEndian: bigEndian))
        let headerSize = is64 ? 32 : 20
        guard count > 0, 8 + headerSize <= bytes.count else { return nil }
        let sliceOffset: Int
        let sliceSize: Int
        if is64 {
            sliceOffset = Int(readUInt64(bytes, at: 8 + 8, bigEndian: bigEndian))
            sliceSize = Int(readUInt64(bytes, at: 8 + 16, bigEndian: bigEndian))
        } else {
            sliceOffset = Int(readUInt32(bytes, at: 8 + 8, bigEndian: bigEndian))
            sliceSize = Int(readUInt32(bytes, at: 8 + 12, bigEndian: bigEndian))
        }
        guard sliceOffset >= 0, sliceSize > 0,
              sliceOffset + sliceSize <= bytes.count
        else { return nil }
        return inspectThin(bytes: bytes, sliceOffset: sliceOffset, sliceSize: sliceSize)
    }

    private static func inspectThin(bytes: [UInt8], sliceOffset: Int, sliceSize: Int) -> GuestSignatureStructure? {
        guard sliceSize >= 28, sliceOffset + sliceSize <= bytes.count else { return nil }
        // MH_MAGIC_64 / MH_MAGIC are stored little-endian on the
        // slices this app signs; the reversed byte order marks a
        // big-endian slice.
        let magic = Array(bytes[sliceOffset..<sliceOffset + 4])
        let bigEndian: Bool
        let is64: Bool
        switch magic {
        case [0xCF, 0xFA, 0xED, 0xFE]: bigEndian = false; is64 = true
        case [0xCE, 0xFA, 0xED, 0xFE]: bigEndian = false; is64 = false
        case [0xFE, 0xED, 0xFA, 0xCF]: bigEndian = true; is64 = true
        case [0xFE, 0xED, 0xFA, 0xCE]: bigEndian = true; is64 = false
        default: return nil
        }
        let headerSize = is64 ? 32 : 28
        let commandCount = Int(readUInt32(bytes, at: sliceOffset + 16, bigEndian: bigEndian))
        var cursor = sliceOffset + headerSize
        var signatureOffset: Int?
        var signatureSize = 0
        for _ in 0..<commandCount {
            guard cursor + 8 <= sliceOffset + sliceSize else { break }
            let command = readUInt32(bytes, at: cursor, bigEndian: bigEndian)
            let commandSize = Int(readUInt32(bytes, at: cursor + 4, bigEndian: bigEndian))
            guard commandSize >= 8 else { break }
            if command == 0x1D { // LC_CODE_SIGNATURE
                signatureOffset = Int(readUInt32(bytes, at: cursor + 8, bigEndian: bigEndian))
                signatureSize = Int(readUInt32(bytes, at: cursor + 12, bigEndian: bigEndian))
            }
            cursor += commandSize
        }
        guard let signatureOffset, signatureOffset > 0, signatureSize >= 12 else { return nil }
        let superBlobStart = sliceOffset + signatureOffset
        guard superBlobStart + 12 <= bytes.count,
              readUInt32(bytes, at: superBlobStart, bigEndian: true) == 0xFADE_0CC0
        else { return nil }
        let superBlobLength = Int(readUInt32(bytes, at: superBlobStart + 4, bigEndian: true))
        let entryCount = Int(readUInt32(bytes, at: superBlobStart + 8, bigEndian: true))
        guard superBlobLength >= 12, entryCount >= 0,
              superBlobStart + superBlobLength <= bytes.count,
              12 + entryCount * 8 <= superBlobLength
        else { return nil }

        var types: [UInt32] = []
        var blobs: [UInt32: (start: Int, length: Int)] = [:]
        for index in 0..<entryCount {
            let entry = superBlobStart + 12 + index * 8
            let type = readUInt32(bytes, at: entry, bigEndian: true)
            let offset = Int(readUInt32(bytes, at: entry + 4, bigEndian: true))
            types.append(type)
            let blobStart = superBlobStart + offset
            guard offset >= 0, blobStart + 8 <= superBlobStart + superBlobLength else { continue }
            let blobLength = Int(readUInt32(bytes, at: blobStart + 4, bigEndian: true))
            guard blobLength >= 8,
                  blobStart + blobLength <= superBlobStart + superBlobLength
            else { continue }
            blobs[type] = (blobStart, blobLength)
        }

        guard let codeDirectory = blobs[0], codeDirectory.length >= 44 else { return nil }
        let cd = codeDirectory.start
        func cdUInt32(_ offset: Int) -> UInt32 {
            readUInt32(bytes, at: cd + offset, bigEndian: true)
        }
        let flags = cdUInt32(12)
        let hashOffset = Int(cdUInt32(16))
        let identOffset = Int(cdUInt32(20))
        let specialCount = Int(cdUInt32(24))
        let hashSize = Int(bytes[cd + 36])
        let teamOffset = codeDirectory.length >= 52 ? Int(cdUInt32(48)) : 0
        var execSegBase: UInt64 = 0
        var execSegLimit: UInt64 = 0
        var execSegFlags: UInt64 = 0
        if codeDirectory.length >= 88 {
            execSegBase = readUInt64(bytes, at: cd + 64, bigEndian: true)
            execSegLimit = readUInt64(bytes, at: cd + 72, bigEndian: true)
            execSegFlags = readUInt64(bytes, at: cd + 80, bigEndian: true)
        }

        func cdString(at offset: Int) -> String? {
            guard offset > 0, offset < codeDirectory.length else { return nil }
            var end = cd + offset
            let limit = cd + codeDirectory.length
            while end < limit && bytes[end] != 0 { end += 1 }
            guard end > cd + offset else { return nil }
            return String(decoding: bytes[(cd + offset)..<end], as: UTF8.self)
        }

        var specialSlots: [Int] = []
        if hashSize > 0 {
            for slot in 1...max(specialCount, 1) where slot <= specialCount {
                let hashStart = cd + hashOffset - slot * hashSize
                guard hashStart >= cd, hashStart + hashSize <= cd + codeDirectory.length
                else { continue }
                if bytes[hashStart..<(hashStart + hashSize)].contains(where: { $0 != 0 }) {
                    specialSlots.append(slot)
                }
            }
        }

        var applicationIdentifier: String?
        var applicationGroups: [String]?
        if let entitlements = blobs[5] {
            let xml = Data(bytes[(entitlements.start + 8)..<(entitlements.start + entitlements.length)])
            if let plist = try? PropertyListSerialization.propertyList(
                from: xml, options: [], format: nil
            ) as? [String: Any] {
                applicationIdentifier = plist["application-identifier"] as? String
                // Key absent reads as empty (blob parsed,
                // no group entitled); only an unparseable
                // or absent blob stays nil.
                applicationGroups =
                    (plist["com.apple.security.application-groups"]
                        as? [String]) ?? []
            }
        }

        return GuestSignatureStructure(
            superBlobTypes: types,
            identifier: cdString(at: identOffset),
            teamIdentifier: cdString(at: teamOffset),
            flags: flags,
            execSegBase: execSegBase,
            execSegLimit: execSegLimit,
            execSegFlags: execSegFlags,
            specialSlots: specialSlots,
            entitlementsApplicationIdentifier: applicationIdentifier,
            hasCMS: (blobs[0x10000]?.length ?? 0) > 8,
            codeDirectoryVersion: cdUInt32(8),
            hashType: bytes[cd + 37],
            pageSizeShift: bytes[cd + 39],
            cmsCertificates: blobs[0x10000].map {
                cmsCertificates(bytes: bytes, blob: $0)
            } ?? [],
            requirementsText: blobs[2].flatMap {
                requirementsText(bytes: bytes, blob: $0)
            },
            entitlementsApplicationGroups: applicationGroups
        )
    }

    // MARK: - Byte / DER helpers

    private static func readUInt32(_ bytes: [UInt8], at offset: Int, bigEndian: Bool) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        let b = Array(bytes[offset..<(offset + 4)])
        if bigEndian {
            return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
        }
        return UInt32(b[3]) << 24 | UInt32(b[2]) << 16 | UInt32(b[1]) << 8 | UInt32(b[0])
    }

    private static func readUInt64(_ bytes: [UInt8], at offset: Int, bigEndian: Bool) -> UInt64 {
        guard offset >= 0, offset + 8 <= bytes.count else { return 0 }
        var value: UInt64 = 0
        if bigEndian {
            for index in 0..<8 { value = value << 8 | UInt64(bytes[offset + index]) }
        } else {
            for index in (0..<8).reversed() { value = value << 8 | UInt64(bytes[offset + index]) }
        }
        return value
    }

    struct DERElement {
        let tag: UInt8
        let start: Int
        let contentStart: Int
        let contentEnd: Int
        var end: Int { contentEnd }
    }

    static func derElement(_ bytes: [UInt8], at offset: Int) -> DERElement? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var cursor = offset + 1
        // Multi-byte tags do not occur in the certificate fields
        // walked here; refuse them rather than misparse.
        guard tag & 0x1F != 0x1F else { return nil }
        let firstLengthByte = bytes[cursor]
        cursor += 1
        let length: Int
        if firstLengthByte & 0x80 == 0 {
            length = Int(firstLengthByte)
        } else {
            let lengthBytes = Int(firstLengthByte & 0x7F)
            guard lengthBytes > 0, lengthBytes <= 4,
                  cursor + lengthBytes <= bytes.count
            else { return nil }
            var value = 0
            for index in 0..<lengthBytes {
                value = value << 8 | Int(bytes[cursor + index])
            }
            length = value
            cursor += lengthBytes
        }
        guard length >= 0, cursor + length <= bytes.count else { return nil }
        return DERElement(tag: tag, start: offset, contentStart: cursor, contentEnd: cursor + length)
    }

    /// Direct children of a constructed DER element; empty when
    /// the content does not walk cleanly to its end.
    static func derChildren(
        _ bytes: [UInt8], of element: DERElement
    ) -> [DERElement] {
        var children: [DERElement] = []
        var cursor = element.contentStart
        while cursor < element.contentEnd {
            guard let child = derElement(bytes, at: cursor),
                  child.end <= element.contentEnd
            else { return [] }
            children.append(child)
            cursor = child.end
        }
        return cursor == element.contentEnd ? children : []
    }

    /// Certificates in a CMS blob wrapper's SignedData
    /// certificate set ([0] IMPLICIT), subject/issuer CNs in
    /// stored order. Empty when the blob is not a parseable
    /// CMS ContentInfo with a certificate set.
    private static func cmsCertificates(
        bytes: [UInt8], blob: (start: Int, length: Int)
    ) -> [GuestCMSCertificateInfo] {
        // Blob wrapper header (magic + length) precedes the
        // ContentInfo SEQUENCE.
        guard blob.length > 8,
              let contentInfo = derElement(bytes, at: blob.start + 8),
              contentInfo.tag == 0x30,
              contentInfo.end <= blob.start + blob.length,
              let signedDataWrapper = derChildren(bytes, of: contentInfo).last,
              signedDataWrapper.tag == 0xA0,
              let signedData = derChildren(bytes, of: signedDataWrapper).first,
              signedData.tag == 0x30
        else { return [] }
        // SignedData children: version, digestAlgorithms,
        // encapContentInfo, [0] certificates OPTIONAL, signerInfos.
        // The certificate set is the [0] that is not inside
        // SignerInfo; take the first [0] child of SignedData.
        guard let certificateSet = derChildren(bytes, of: signedData)
            .first(where: { $0.tag == 0xA0 })
        else { return [] }
        return derChildren(bytes, of: certificateSet)
            .filter { $0.tag == 0x30 }
            .map { certificate in
                let der = Data(bytes[certificate.start..<certificate.end])
                return GuestCMSCertificateInfo(
                    subjectCommonName: subjectCommonName(certificateDER: der),
                    issuerCommonName: issuerCommonName(certificateDER: der),
                    subjectOrganizationalUnit: subjectOrganizationalUnit(
                        certificateDER: der
                    ),
                    issuerOrganizationalUnit: certificateNameAttribute(
                        certificateDER: der, isSubject: false,
                        oidContent: [0x55, 0x04, 0x0B]
                    )
                )
            }
    }

    /// Subject common name of an X.509 certificate in DER form.
    public static func subjectCommonName(certificateDER: Data) -> String? {
        certificateNameAttribute(
            certificateDER: certificateDER, isSubject: true,
            oidContent: [0x55, 0x04, 0x03]
        )
    }

    /// Name attribute by OID content bytes (2.5.4.3 CN encodes
    /// as 55 04 03, 2.5.4.11 OU as 55 04 0B) inside an X.501
    /// Name: SEQUENCE OF SET OF SEQUENCE { OID, value }.
    private static func attributeValue(
        inName name: DERElement, bytes: [UInt8], oidContent: [UInt8]
    ) -> String? {
        var cursor = name.contentStart
        while cursor < name.contentEnd {
            guard let rdn = derElement(bytes, at: cursor) else { return nil }
            var inner = rdn.contentStart
            while inner < rdn.contentEnd {
                guard let attribute = derElement(bytes, at: inner),
                      let oid = derElement(bytes, at: attribute.contentStart),
                      let value = derElement(bytes, at: oid.end)
                else { return nil }
                if Array(bytes[oid.contentStart..<oid.contentEnd]) == oidContent {
                    return derString(value, bytes: bytes)
                }
                inner = attribute.end
            }
            cursor = rdn.end
        }
        return nil
    }

    // MARK: - Requirements decompile

    /// Decompile a requirements superblob's designated
    /// requirement (entry type 3) to text for diagnostics, e.g.
    /// `identifier "com.example.host" and anchor apple generic
    /// and certificate leaf[subject.CN] = "Apple Development:
    /// ..." and certificate 1[field.1.2.840.113635.100.6.2.1]
    /// exists`. Covers the opcodes the guest signer and codesign
    /// emit; unknown opcodes render as `op<N>` and stop the
    /// walk rather than guessing a length.
    private static func requirementsText(
        bytes: [UInt8], blob: (start: Int, length: Int)
    ) -> String? {
        guard blob.length >= 20,
              readUInt32(bytes, at: blob.start, bigEndian: true) == 0xFADE_0C01
        else { return nil }
        let count = Int(readUInt32(bytes, at: blob.start + 8, bigEndian: true))
        var requirementStart: Int?
        for index in 0..<count {
            let entry = blob.start + 12 + index * 8
            guard entry + 8 <= blob.start + blob.length else { break }
            if readUInt32(bytes, at: entry, bigEndian: true) == 3 {
                requirementStart = blob.start
                    + Int(readUInt32(bytes, at: entry + 4, bigEndian: true))
            }
        }
        guard let requirementStart,
              requirementStart + 12 <= blob.start + blob.length,
              readUInt32(bytes, at: requirementStart, bigEndian: true)
                  == 0xFADE_0C00
        else { return nil }
        let requirementLength = Int(
            readUInt32(bytes, at: requirementStart + 4, bigEndian: true)
        )
        let end = min(
            requirementStart + requirementLength, blob.start + blob.length
        )
        var cursor = requirementStart + 12 // magic, length, exprForm

        func word() -> UInt32? {
            guard cursor + 4 <= end else { return nil }
            defer { cursor += 4 }
            return readUInt32(bytes, at: cursor, bigEndian: true)
        }
        func countedString() -> String? {
            guard let length = word() else { return nil }
            let count = Int(length)
            guard cursor + count <= end else { return nil }
            let string = String(
                decoding: bytes[cursor..<cursor + count], as: UTF8.self
            )
            cursor += count + (4 - count % 4) % 4
            return string
        }
        func countedOID() -> String? {
            guard let length = word() else { return nil }
            let count = Int(length)
            guard count > 0, cursor + count <= end else { return nil }
            let content = Array(bytes[cursor..<cursor + count])
            cursor += count + (4 - count % 4) % 4
            var arcs = [Int(content[0]) / 40, Int(content[0]) % 40]
            var value = 0
            for byte in content.dropFirst() {
                value = value << 7 | Int(byte & 0x7F)
                if byte & 0x80 == 0 {
                    arcs.append(value)
                    value = 0
                }
            }
            return arcs.map(String.init).joined(separator: ".")
        }
        func matchSuffix() -> String? {
            guard let match = word() else { return nil }
            switch match {
            case 0: return " exists"
            case 1: return countedString().map { " = \"\($0)\"" }
            case 2: return countedString().map { " ~ \"\($0)\"" }
            case 3: return countedString().map { " < \"\($0)\"" }
            case 4: return countedString().map { " > \"\($0)\"" }
            case 5: return countedString().map { " <= \"\($0)\"" }
            case 6: return countedString().map { " >= \"\($0)\"" }
            default: return nil
            }
        }
        func slotName(_ slot: UInt32) -> String {
            switch slot {
            case 0: return "leaf"
            case 0xFFFF_FFFF: return "anchor"
            default: return "\(slot)"
            }
        }
        func expression() -> String? {
            guard let opcode = word() else { return nil }
            switch opcode {
            case 0: return "false"
            case 1: return "true"
            case 2: // opIdent
                return countedString().map { "identifier \"\($0)\"" }
            case 3: return "anchor apple"
            case 6: // opAnd
                guard let lhs = expression(), let rhs = expression()
                else { return nil }
                return "\(lhs) and \(rhs)"
            case 7: // opOr
                guard let lhs = expression(), let rhs = expression()
                else { return nil }
                return "(\(lhs) or \(rhs))"
            case 8: // opCDHash
                guard let length = word() else { return nil }
                cursor += Int(length) + (4 - Int(length) % 4) % 4
                return "cdhash"
            case 9: return "!" + (expression() ?? "?")
            case 11: // opCertField
                guard let slot = word(), let field = countedString(),
                      let suffix = matchSuffix()
                else { return nil }
                return "certificate \(slotName(slot))[\(field)]\(suffix)"
            case 14: // opCertGeneric
                guard let slot = word(), let oid = countedOID(),
                      let suffix = matchSuffix()
                else { return nil }
                return "certificate \(slotName(slot))[field.\(oid)]\(suffix)"
            case 15: return "anchor apple generic"
            default: return "op\(opcode)"
            }
        }
        return expression()
    }

    private static func derString(_ element: DERElement, bytes: [UInt8]) -> String? {
        let content = Array(bytes[element.contentStart..<element.contentEnd])
        switch element.tag {
        case 0x0C, 0x13, 0x16, 0x14: // UTF8 / Printable / IA5 / Teletex
            return String(decoding: content, as: UTF8.self)
        case 0x1E: // BMPString, UTF-16BE
            var scalars: [UInt16] = []
            var index = 0
            while index + 1 < content.count {
                scalars.append(UInt16(content[index]) << 8 | UInt16(content[index + 1]))
                index += 2
            }
            return String(decoding: scalars, as: UTF16.self)
        default:
            return nil
        }
    }
}
