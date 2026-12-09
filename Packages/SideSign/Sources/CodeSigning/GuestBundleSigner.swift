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
//    and no resource directory is built or sealed: the only
//    special slot is the designated requirement (slot 2), so the
//    superblob holds exactly CodeDirectory, requirements and CMS.
//  - `execSegFlags` is 0, `execSegBase` is 0 and `execSegLimit`
//    is the `__TEXT` segment's vmsize.
//  - The superblob carries 16 bytes of tail padding, counted in
//    the `LC_CODE_SIGNATURE` data size.
//  - The CodeDirectory team is the signing certificate's subject
//    OU, gated against the host profile's team before signing.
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
    /// (entry type 3, `kSecDesignatedRequirementType`):
    /// `identifier "<id>" and anchor apple generic and
    /// certificate leaf[subject.OU] = "<team>"`.
    public static func designatedRequirements(identifier: String, teamIdentifier: String) -> Data {
        func countedString(_ string: String) -> Data {
            let bytes = Data(string.utf8)
            var data = Data()
            data.writeUInt32BigEndian(UInt32(bytes.count))
            data += bytes
            let pad = (4 - (bytes.count % 4)) % 4
            if pad > 0 { data += Data(repeating: 0, count: pad) }
            return data
        }
        func op(_ opcode: UInt32, _ payload: Data = Data()) -> Data {
            var data = Data()
            data.writeUInt32BigEndian(opcode)
            data += payload
            return data
        }

        // opIdent = 2, opAppleGenericAnchor = 15,
        // opCertField = 11, opAnd = 6.
        let ident = op(2, countedString(identifier))
        let anchor = op(15)
        var certFieldPayload = Data()
        certFieldPayload.writeUInt32BigEndian(0) // leaf certificate slot
        certFieldPayload += countedString("subject.OU")
        certFieldPayload.writeUInt32BigEndian(0) // matchEqual
        certFieldPayload += countedString(teamIdentifier)
        let certField = op(11, certFieldPayload)
        let expression = op(6, ident + op(6, anchor + certField))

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

        // The CodeDirectory team is the certificate's OU; library
        // validation compares it with the host process's team,
        // which is the host profile's team. A mismatch can never
        // load, so report it as itself instead of signing anyway
        // and surfacing a generic validation failure at launch.
        guard let certificateTeam = keyStore.certificate.organizationalUnit,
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

        let cmsSigner = CMSSigner(p12Data: try keyStore.exportP12(), password: "")

        let root = appBundle.fileURL.resolvingSymlinksInPath()
        for item in try collectNestedItems(in: root) {
            try signItem(
                at: item,
                isMainBundle: false,
                hostBundleIdentifier: hostBundleIdentifier,
                certificateTeam: certificateTeam,
                cmsSigner: cmsSigner
            )
            progress?.completedUnitCount += 1
        }
        try signItem(
            at: root,
            isMainBundle: true,
            hostBundleIdentifier: hostBundleIdentifier,
            certificateTeam: certificateTeam,
            cmsSigner: cmsSigner
        )
        progress?.completedUnitCount += 1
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
                cmsSigner: cmsSigner
            )
            try signed.write(to: resolvedURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: resolvedURL.path
            )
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
            cmsSigner: cmsSigner
        )
        try signed.write(to: executableURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executableURL.path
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
                teamIdentifier: teamIdentifier, cmsSign: cmsSign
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
            teamIdentifier: teamIdentifier, cmsSign: cmsSign
        )
    }

    static func sign(
        binaryData: Data,
        identifier: String,
        teamIdentifier: String,
        cmsSigner: CMSSigner
    ) throws -> Data {
        try sign(
            binaryData: binaryData, identifier: identifier,
            teamIdentifier: teamIdentifier,
            cmsSign: { try cmsSigner.sign(codeDirectoryData: $0) }
        )
    }

    private static func signFat(
        binaryData: Data,
        identifier: String,
        teamIdentifier: String,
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
                cmsSign: cmsSign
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
        let cpuType = u32(4)
        let pageSizeShift: UInt8 = (cpuType == 0x0100_000C || cpuType == 12) ? 14 : 12
        let pageSize = 1 << Int(pageSizeShift)

        var linkeditOffset: Int?
        var linkeditFileOffset: UInt64 = 0
        var linkeditFileSize: UInt64 = 0
        var textVMSize: UInt64 = 0
        var signatureCommandOffset: Int?
        var signatureDataOffset: UInt32 = 0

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
                } else if name == "__LINKEDIT" {
                    linkeditOffset = cursor
                    linkeditFileOffset = fileOffset
                    linkeditFileSize = fileSize
                }
            } else if command == CodeSigningConstants.LC_CODE_SIGNATURE {
                signatureCommandOffset = cursor
                signatureDataOffset = u32(cursor + 8)
            }
            cursor += commandSize
        }

        guard let linkeditOffset else {
            throw GuestSigningError.invalidGuestBundle(cause: "Mach-O has no __LINKEDIT segment")
        }

        var codeLimit: Int
        if signatureCommandOffset != nil && signatureDataOffset > 0 {
            codeLimit = Int(signatureDataOffset)
        } else {
            codeLimit = Int(linkeditFileOffset + linkeditFileSize)
        }
        if codeLimit % 16 != 0 { codeLimit += 16 - codeLimit % 16 }

        let requirementsBlob = GuestSignatureBlobs.designatedRequirements(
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
            let newLinkeditVMSize = ((newLinkeditFileSize + UInt64(pageSize) - 1)
                / UInt64(pageSize)) * UInt64(pageSize)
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
            // Requirements is the only special slot: no Info.plist,
            // resource directory or entitlements slot is sealed.
            codeDirectory.setSpecialSlot(
                CodeSigningConstants.CSSLOT_REQUIREMENTS, data: requirementsBlob
            )
            let codeDirectoryData = codeDirectory.build()

            let superBlob = SuperBlobBuilder()
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_CODEDIRECTORY, data: codeDirectoryData
            )
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_REQUIREMENTS, data: requirementsBlob
            )
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_SIGNATURESLOT,
                data: try cmsSign(codeDirectoryData)
            )
            // 16 bytes of tail padding, counted in the signature
            // size written to LC_CODE_SIGNATURE / __LINKEDIT.
            let superBlobData = superBlob.build() + Data(repeating: 0, count: 16)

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
    /// Whether a non-empty CMS blob is present.
    public let hasCMS: Bool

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
        hasCMS: Bool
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
        let bytes = [UInt8](certificateDER)
        // Certificate ::= SEQUENCE { tbsCertificate SEQUENCE {
        //   [0] version OPTIONAL, serialNumber INTEGER,
        //   signature SEQUENCE, issuer Name, ... } }
        guard let certificate = derElement(bytes, at: 0), certificate.tag == 0x30,
              let tbs = derElement(bytes, at: certificate.contentStart),
              tbs.tag == 0x30
        else { return nil }
        var cursor = tbs.contentStart
        var fieldsSeen = 0
        // Walk to the issuer: skip version (if present), serial
        // and signature algorithm, in that order.
        while cursor < tbs.contentEnd {
            guard let element = derElement(bytes, at: cursor) else { return nil }
            if fieldsSeen == 0 && element.tag == 0xA0 {
                cursor = element.end
                continue
            }
            fieldsSeen += 1
            if fieldsSeen == 3 {
                return commonName(inName: element, bytes: bytes)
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
        if let entitlements = blobs[5] {
            let xml = Data(bytes[(entitlements.start + 8)..<(entitlements.start + entitlements.length)])
            if let plist = try? PropertyListSerialization.propertyList(
                from: xml, options: [], format: nil
            ) as? [String: Any] {
                applicationIdentifier = plist["application-identifier"] as? String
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
            hasCMS: (blobs[0x10000]?.length ?? 0) > 8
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

    private struct DERElement {
        let tag: UInt8
        let contentStart: Int
        let contentEnd: Int
        var end: Int { contentEnd }
    }

    private static func derElement(_ bytes: [UInt8], at offset: Int) -> DERElement? {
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
        return DERElement(tag: tag, contentStart: cursor, contentEnd: cursor + length)
    }

    /// Common name (OID 2.5.4.3) inside an X.501 Name:
    /// SEQUENCE OF SET OF SEQUENCE { OID, value }.
    private static func commonName(inName name: DERElement, bytes: [UInt8]) -> String? {
        var cursor = name.contentStart
        while cursor < name.contentEnd {
            guard let rdn = derElement(bytes, at: cursor) else { return nil }
            var inner = rdn.contentStart
            while inner < rdn.contentEnd {
                guard let attribute = derElement(bytes, at: inner),
                      let oid = derElement(bytes, at: attribute.contentStart),
                      let value = derElement(bytes, at: oid.end)
                else { return nil }
                // 2.5.4.3 encodes as 55 04 03.
                if Array(bytes[oid.contentStart..<oid.contentEnd]) == [0x55, 0x04, 0x03] {
                    return derString(value, bytes: bytes)
                }
                inner = attribute.end
            }
            cursor = rdn.end
        }
        return nil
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
