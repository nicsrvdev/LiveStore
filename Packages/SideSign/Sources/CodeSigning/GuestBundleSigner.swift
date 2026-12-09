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
//  Why this does not reuse `CodeSigner.sign` (CodeSignKit) the way
//  the sideload path does — the pinned CodeSignKit revision
//  (d0c6771) produces three things library validation rejects or
//  that are inconsistent for a guest, and none of them can be
//  corrected from outside because they are hashed into the
//  CodeDirectory special slots and CMS-signed:
//
//  1. Identifier / entitlements mismatch. `CodeSigner.sign` takes
//     the CodeDirectory identifier from each bundle's Info.plist
//     (the guest's bundle ID) with no override parameter, while the
//     entitlements prepared from the host provisioning profile keep
//     `application-identifier = <team>.<host bundle ID>`. A main
//     executable whose application-identifier does not match its
//     signing identifier is not a validly entitled binary.
//     Base LiveContainer avoids this by passing the *host* bundle
//     ID to ZSign for every Mach-O; here the equivalent consistency
//     is reached the other way round: the identifier stays the
//     guest's own bundle ID and the entitlements are constructed
//     per guest bundle (`application-identifier =
//     <team>.<guest bundle ID>`, see `GuestEntitlementsBuilder`).
//     Library validation compares teams, not identifiers, so a
//     guest signed by the host's team passes once the signature
//     itself is consistent.
//  2. Designated requirement stored under the wrong type.
//     `RequirementsCompiler` wraps the designated requirement in a
//     requirements superblob entry of type 1
//     (`kSecHostRequirementType`) instead of 3
//     (`kSecDesignatedRequirementType`). A host requirement is
//     evaluated against the *host* process, whose identifier is
//     the host bundle ID, so an `identifier "<guest>"` host
//     requirement cannot be satisfied by the host.
//  3. DER entitlements boolean encoding. `DEREncoder` encodes
//     `true` as `01 01 01`; DER requires `01 01 FF`. The DER
//     entitlements slot is what the kernel parses, so a
//     non-canonical boolean (e.g. `get-task-allow`) risks the
//     whole entitlements blob being rejected.
//
//  This signer therefore builds the Mach-O signature itself from
//  CodeSignKit's public primitives (`CMSSigner`,
//  `CodeDirectoryBuilder`, `CodeResourcesBuilder`,
//  `SuperBlobBuilder`, `MachOParser`) with the three points above
//  corrected, plus `CS_EXECSEG_MAIN_BINARY` only (no
//  `CS_EXECSEG_ALLOW_UNSIGNED` on an entitled main binary) and a
//  page-aligned `__LINKEDIT` vmsize. The sideload path
//  (`AppBundleSigner.signApp`) is intentionally untouched.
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
    /// The guest bundle or one of its Mach-O files cannot be signed.
    case invalidGuestBundle(cause: String)

    public var errorDescription: String? {
        switch self {
        case .certificateTeamMissing:
            return "The signing certificate has no team identifier (subject OU)."
        case .teamMismatch(let certificateTeam, let profileTeam):
            return "Certificate team \(certificateTeam) does not match host profile team \(profileTeam); the guest would fail library validation."
        case .invalidGuestBundle(let cause):
            return "The guest app is invalid: \(cause)"
        }
    }
}

/// Construction of the entitlements a guest bundle is signed with.
///
/// The guest runs in the host process, so its entitlements are not
/// process entitlements; they only have to form a consistent,
/// validly entitled signature for library validation. The set is
/// the host profile's entitlements filtered the same way the
/// sideload path filters them (keys the guest already had, plus
/// the identity keys), except the identity values are rewritten
/// for the guest bundle so that `application-identifier` matches
/// the CodeDirectory identifier (`<team>.<bundle ID>` for
/// identifier `<bundle ID>`) and the team is the signing
/// certificate's team.
public enum GuestEntitlementsBuilder {

    /// Entitlements for one guest bundle (main app or app extension).
    ///
    /// - Parameters:
    ///   - bundleIdentifier: The bundle's own `CFBundleIdentifier`;
    ///     also its CodeDirectory identifier.
    ///   - teamIdentifier: The signing certificate's team (subject
    ///     OU), which is also the CodeDirectory team.
    ///   - hostProfileEntitlements: Entitlements from the host app's
    ///     `embedded.mobileprovision`.
    ///   - existingEntitlements: Entitlements the guest bundle was
    ///     signed with before (empty for a never-signed guest).
    public static func entitlements(
        bundleIdentifier: String,
        teamIdentifier: String,
        hostProfileEntitlements: [String: any Sendable],
        existingEntitlements: [String: any Sendable]
    ) -> [String: any Sendable] {
        let alwaysKeep: Set<String> = [
            "application-identifier",
            "com.apple.developer.team-identifier",
            "get-task-allow",
        ]
        var result: [String: any Sendable] = [:]
        for (key, value) in hostProfileEntitlements {
            if key == "keychain-access-groups" {
                // Only groups the guest already had, re-prefixed
                // with the signing team (same rule as sideload).
                if let groups = existingEntitlements[key] as? [String] {
                    result[key] = groups.map { group -> String in
                        if let separator = group.firstIndex(of: ".") {
                            return teamIdentifier + String(group[separator...])
                        }
                        return "\(teamIdentifier).\(group)"
                    }
                }
                continue
            }
            if existingEntitlements[key] != nil || alwaysKeep.contains(key) {
                result[key] = value
            }
        }
        // Identity values always describe this guest bundle and the
        // signing team, never the host bundle the profile was
        // issued for.
        result["application-identifier"] = "\(teamIdentifier).\(bundleIdentifier)"
        result["com.apple.developer.team-identifier"] = teamIdentifier
        return result
    }
}

/// Signature blobs whose exact encoding library validation depends
/// on, built here instead of taken from CodeSignKit (see file
/// header, points 2 and 3).
public enum GuestSignatureBlobs {

    /// Requirements superblob holding one designated requirement
    /// (entry type 3, `kSecDesignatedRequirementType`):
    /// `identifier "<id>" and anchor apple generic and
    /// certificate leaf[subject.OU] = "<team>"` — the same
    /// expression CodeSignKit compiles, under the correct type.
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

    /// DER encoding of an entitlements dictionary, in the form the
    /// kernel's DER entitlements slot expects: a SET of
    /// SEQUENCE { UTF8String key, value }, arrays as SEQUENCE,
    /// booleans as canonical DER (`01 01 FF` for true).
    public static func derEntitlements(_ entitlements: [String: any Sendable]) -> Data? {
        encodeValue(entitlements)
    }

    private static func encodeTLV(tag: UInt8, value: Data) -> Data {
        var data = Data([tag])
        if value.count < 128 {
            data.append(UInt8(value.count))
        } else {
            var length = value.count
            var bytes: [UInt8] = []
            while length > 0 {
                bytes.insert(UInt8(length & 0xFF), at: 0)
                length >>= 8
            }
            data.append(UInt8(0x80 | bytes.count))
            data += Data(bytes)
        }
        data += value
        return data
    }

    private static func encodeValue(_ value: Any) -> Data? {
        // NSNumber first: a plist boolean bridges to NSNumber with
        // objCType "c"/"B", and NSNumber(1) would also cast to Bool.
        if let number = value as? NSNumber {
            let type = String(cString: number.objCType)
            if type == "c" || type == "B" {
                return encodeTLV(tag: 0x01, value: Data([number.boolValue ? 0xFF : 0x00]))
            }
            var raw = withUnsafeBytes(of: number.int64Value.bigEndian) { Array($0) }
            while raw.count > 1 && raw[0] == 0 && (raw[1] & 0x80) == 0 { raw.removeFirst() }
            while raw.count > 1 && raw[0] == 0xFF && (raw[1] & 0x80) != 0 { raw.removeFirst() }
            return encodeTLV(tag: 0x02, value: Data(raw))
        }
        if let bool = value as? Bool {
            return encodeTLV(tag: 0x01, value: Data([bool ? 0xFF : 0x00]))
        }
        if let string = value as? String {
            return encodeTLV(tag: 0x0C, value: Data(string.utf8))
        }
        if let data = value as? Data {
            return encodeTLV(tag: 0x04, value: data)
        }
        if let array = value as? [Any] {
            var payload = Data()
            for element in array {
                guard let encoded = encodeValue(element) else { return nil }
                payload += encoded
            }
            return encodeTLV(tag: 0x30, value: payload)
        }
        if let dictionary = value as? [String: Any] {
            var pairs: [Data] = []
            for (key, element) in dictionary {
                guard let encodedValue = encodeValue(element) else { return nil }
                let pair = encodeTLV(
                    tag: 0x30,
                    value: encodeTLV(tag: 0x0C, value: Data(key.utf8)) + encodedValue
                )
                pairs.append(pair)
            }
            pairs.sort { $0.lexicographicallyPrecedes($1) }
            return encodeTLV(tag: 0x31, value: pairs.reduce(Data(), +))
        }
        return nil
    }
}

/// Signs a guest `.app` bundle in place with the active certificate
/// and the host app's provisioning profile.
public struct GuestBundleSigner: Sendable {
    public let team: Team
    public let keyStore: KeyStore

    public init(team: Team, keyStore: KeyStore) {
        self.team = team
        self.keyStore = keyStore
    }

    /// Sign the guest bundle at `appURL`.
    ///
    /// Nested bundles and loose Mach-O files are signed before
    /// their parents (deepest first) so each bundle's
    /// CodeResources seals the final bytes of its contents; the
    /// main bundle is signed last. Nothing in the bundle is
    /// modified after its parent is signed.
    public func signGuestApp(
        at appURL: URL,
        hostProfile: ProvisioningProfile,
        progress: Progress? = nil
    ) throws {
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
                hostProfile: hostProfile,
                certificateTeam: certificateTeam,
                cmsSigner: cmsSigner
            )
            progress?.completedUnitCount += 1
        }
        try signItem(
            at: root,
            isMainBundle: true,
            hostProfile: hostProfile,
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
        // Deepest first: children are final before a parent bundle
        // seals them into its CodeResources.
        return items.sorted { $0.pathComponents.count > $1.pathComponents.count }
    }

    private static func existingEntitlements(at bundleURL: URL) -> [String: any Sendable] {
        guard let xml = try? MachOParser.entitlements(at: bundleURL), !xml.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(
                  from: Data(xml.utf8), options: [], format: nil
              ) as? [String: any Sendable]
        else { return [:] }
        return plist
    }

    // MARK: - Item signing

    private func signItem(
        at url: URL,
        isMainBundle: Bool,
        hostProfile: ProvisioningProfile,
        certificateTeam: String,
        cmsSigner: CMSSigner
    ) throws {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        guard isDirectory else {
            // Loose Mach-O (dylib / helper): identifier is the file
            // name, no entitlements, team is the certificate's —
            // the same shape a normally signed library has.
            let signed = try GuestMachOSigner.sign(
                binaryData: try Data(contentsOf: url),
                identifier: url.lastPathComponent,
                teamIdentifier: certificateTeam,
                entitlements: nil,
                infoPlistData: nil,
                codeResourcesData: nil,
                cmsSigner: cmsSigner
            )
            try signed.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: url.path
            )
            return
        }

        guard let executableURL = MachOParser.findExecutable(at: url),
              MachOParser.isMachOBinary(at: executableURL)
        else {
            // Pure resource bundle: sealed by its parent's
            // CodeResources, nothing to sign.
            if isMainBundle {
                throw GuestSigningError.invalidGuestBundle(
                    cause: "Guest main executable not found in \(url.path)"
                )
            }
            return
        }

        let infoPlistURL = [
            url.appendingPathComponent("Info.plist"),
            url.appendingPathComponent("Contents/Info.plist"),
        ].first { FileManager.default.fileExists(atPath: $0.path) }
        let infoPlistData = try infoPlistURL.map { try Data(contentsOf: $0) }
        var bundleIdentifier = url.deletingPathExtension().lastPathComponent
        if let infoPlistData,
           let plist = try? PropertyListSerialization.propertyList(
               from: infoPlistData, options: [], format: nil
           ) as? [String: any Sendable],
           let identifier = plist["CFBundleIdentifier"] as? String {
            bundleIdentifier = identifier
        }

        let extensionName = url.pathExtension.lowercased()
        let isAppLike = isMainBundle || extensionName == "app" || extensionName == "appex"

        // The host profile is written before CodeResources is
        // built so it is sealed with its final bytes (same as the
        // previous behaviour for the main bundle and extensions).
        if isAppLike {
            try hostProfile.data.write(
                to: url.appendingPathComponent("embedded.mobileprovision")
            )
        }

        let codeResourcesData = try CodeResourcesBuilder(
            bundleURL: url,
            executableName: executableURL.lastPathComponent
        ).build()
        let codeSignatureDirectory = url.appendingPathComponent("_CodeSignature")
        try FileManager.default.createDirectory(
            at: codeSignatureDirectory, withIntermediateDirectories: true
        )
        try codeResourcesData.write(
            to: codeSignatureDirectory.appendingPathComponent("CodeResources"),
            options: .atomic
        )

        let entitlements: [String: any Sendable]? = isAppLike
            ? GuestEntitlementsBuilder.entitlements(
                bundleIdentifier: bundleIdentifier,
                teamIdentifier: certificateTeam,
                hostProfileEntitlements: hostProfile.entitlements,
                // Read before this bundle's executable is
                // re-signed; nested items signed earlier do not
                // affect it.
                existingEntitlements: Self.existingEntitlements(at: url)
            )
            : nil

        let signed = try GuestMachOSigner.sign(
            binaryData: try Data(contentsOf: executableURL),
            identifier: bundleIdentifier,
            teamIdentifier: certificateTeam,
            entitlements: entitlements,
            infoPlistData: infoPlistData,
            codeResourcesData: codeResourcesData,
            cmsSigner: cmsSigner
        )
        try signed.write(to: executableURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: executableURL.path
        )
    }
}

/// Mach-O signing for guest binaries: CodeSignKit's layout with
/// the corrections listed in the file header.
enum GuestMachOSigner {

    static func sign(
        binaryData: Data,
        identifier: String,
        teamIdentifier: String,
        entitlements: [String: any Sendable]?,
        infoPlistData: Data?,
        codeResourcesData: Data?,
        cmsSigner: CMSSigner
    ) throws -> Data {
        guard binaryData.count >= 4 else {
            throw GuestSigningError.invalidGuestBundle(cause: "Mach-O binary too short")
        }
        let magic = binaryData.readUInt32(at: 0)
        if magic == CodeSigningConstants.FAT_MAGIC || magic == CodeSigningConstants.FAT_CIGAM
            || magic == CodeSigningConstants.FAT_MAGIC_64 || magic == CodeSigningConstants.FAT_CIGAM_64 {
            return try signFat(
                binaryData: binaryData, identifier: identifier,
                teamIdentifier: teamIdentifier, entitlements: entitlements,
                infoPlistData: infoPlistData, codeResourcesData: codeResourcesData,
                cmsSigner: cmsSigner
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
            teamIdentifier: teamIdentifier, entitlements: entitlements,
            infoPlistData: infoPlistData, codeResourcesData: codeResourcesData,
            cmsSigner: cmsSigner
        )
    }

    private static func signFat(
        binaryData: Data,
        identifier: String,
        teamIdentifier: String,
        entitlements: [String: any Sendable]?,
        infoPlistData: Data?,
        codeResourcesData: Data?,
        cmsSigner: CMSSigner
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
                entitlements: entitlements, infoPlistData: infoPlistData,
                codeResourcesData: codeResourcesData, cmsSigner: cmsSigner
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
        entitlements: [String: any Sendable]?,
        infoPlistData: Data?,
        codeResourcesData: Data?,
        cmsSigner: CMSSigner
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
        let fileType = u32(12)
        let isExecutable = fileType == CodeSigningConstants.MH_EXECUTE
        let pageSizeShift: UInt8 = (cpuType == 0x0100_000C || cpuType == 12) ? 14 : 12
        let pageSize = 1 << Int(pageSizeShift)

        var linkeditOffset: Int?
        var linkeditFileOffset: UInt64 = 0
        var linkeditFileSize: UInt64 = 0
        var textFileOffset: UInt64 = 0
        var textFileSize: UInt64 = 0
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
                let fileOffset: UInt64
                let fileSize: UInt64
                if command == CodeSigningConstants.LC_SEGMENT_64 {
                    fileOffset = swap ? sliceData.readUInt64(at: cursor + 40).byteSwapped
                                      : sliceData.readUInt64(at: cursor + 40)
                    fileSize = swap ? sliceData.readUInt64(at: cursor + 48).byteSwapped
                                    : sliceData.readUInt64(at: cursor + 48)
                } else {
                    fileOffset = UInt64(u32(cursor + 32))
                    fileSize = UInt64(u32(cursor + 36))
                }
                if name == "__TEXT" {
                    textFileOffset = fileOffset
                    textFileSize = fileSize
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
        var entitlementsBlob: Data?
        var derEntitlementsBlob: Data?
        if let entitlements {
            let xml = try PropertyListSerialization.data(
                fromPropertyList: entitlements, format: .xml, options: 0
            )
            var blob = Data()
            blob.writeUInt32BigEndian(CodeSigningConstants.CSMAGIC_ENTITLEMENTS)
            blob.writeUInt32BigEndian(UInt32(8 + xml.count))
            blob += xml
            entitlementsBlob = blob
            if let der = GuestSignatureBlobs.derEntitlements(entitlements) {
                var derBlob = Data()
                derBlob.writeUInt32BigEndian(CodeSigningConstants.CSMAGIC_DER_ENTITLEMENTS)
                derBlob.writeUInt32BigEndian(UInt32(8 + der.count))
                derBlob += der
                derEntitlementsBlob = derBlob
            }
        }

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
                execSegBase: textFileOffset,
                execSegLimit: textFileSize,
                // Main binary only; never ALLOW_UNSIGNED on an
                // entitled guest executable.
                execSegFlags: isExecutable ? CodeSigningConstants.CS_EXECSEG_MAIN_BINARY : 0
            )
            if let infoPlistData {
                codeDirectory.setSpecialSlot(
                    CodeSigningConstants.CSSLOT_INFOSLOT, data: infoPlistData
                )
            }
            codeDirectory.setSpecialSlot(
                CodeSigningConstants.CSSLOT_REQUIREMENTS, data: requirementsBlob
            )
            if let codeResourcesData {
                codeDirectory.setSpecialSlot(
                    CodeSigningConstants.CSSLOT_RESOURCEDIR, data: codeResourcesData
                )
            }
            if let entitlementsBlob {
                codeDirectory.setSpecialSlot(
                    CodeSigningConstants.CSSLOT_ENTITLEMENTS, data: entitlementsBlob
                )
            }
            if let derEntitlementsBlob {
                codeDirectory.setSpecialSlot(
                    CodeSigningConstants.CSSLOT_DER_ENTITLEMENTS, data: derEntitlementsBlob
                )
            }
            let codeDirectoryData = codeDirectory.build()

            let superBlob = SuperBlobBuilder()
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_CODEDIRECTORY, data: codeDirectoryData
            )
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_REQUIREMENTS, data: requirementsBlob
            )
            if let entitlementsBlob {
                superBlob.addBlob(
                    type: CodeSigningConstants.CSSLOT_ENTITLEMENTS, data: entitlementsBlob
                )
            }
            if let derEntitlementsBlob {
                superBlob.addBlob(
                    type: CodeSigningConstants.CSSLOT_DER_ENTITLEMENTS, data: derEntitlementsBlob
                )
            }
            superBlob.addBlob(
                type: CodeSigningConstants.CSSLOT_SIGNATURESLOT,
                data: try cmsSigner.sign(codeDirectoryData: codeDirectoryData)
            )
            let superBlobData = superBlob.build()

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
