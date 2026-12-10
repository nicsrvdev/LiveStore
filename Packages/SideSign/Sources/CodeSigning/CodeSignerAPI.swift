//
//  CodeSignerAPI.swift
//  SideSign
//
//  Created by Magesh K on 30/08/26.
//  Copyright © 2026 SideSign. All rights reserved.
//

import Foundation
import CodeSignKit

public protocol CodeSignerAPI: Sendable {
    var team: Team { get }
    var keyStore: KeyStore { get }

    func signApp(at appURL: URL, provisioningProfiles profiles: [ProvisioningProfile], progress: Progress?) async throws
}

public extension CodeSignerAPI {
    func signApp(at appURL: URL, provisioningProfiles profiles: [ProvisioningProfile]) async throws {
        try await signApp(at: appURL, provisioningProfiles: profiles, progress: nil)
    }
}

/// Which profile entitlements end up in the signature.
///
/// The profile is the grant: AMFI only accepts signed
/// entitlements the profile carries, so keeping a profile
/// entitlement can never exceed what the certificate/team
/// was given. When the bundle's declared entitlements are
/// readable, the historical declared-only filter applies
/// (profile keys the app never declared are dropped, except
/// the identity keys and application-groups, and declared
/// keychain groups are re-prefixed with the profile team).
///
/// When the declared entitlements cannot be read at all
/// (empty: unsigned/ad-hoc bundle whose Mach-O carries no
/// parseable entitlements blob), declared-only filtering
/// would strip nearly everything the profile granted —
/// keychain-access-groups, increased-memory-limit,
/// healthkit, and (before its exemption) application-groups
/// — silently signing a host whose guests then have no app
/// group or keychain isolation even though provisioning
/// assigned them. In that case the profile entitlements are
/// kept wholesale: they were enabled for this App ID from
/// the app's declarations at provisioning time (or ensured
/// for the host), and their values (keychain groups
/// included) are already team-prefixed by the portal.
public enum ProfileEntitlementFilter {

    public static func filtered(
        profileEntitlements: [String: any Sendable],
        declaredEntitlements: [String: any Sendable],
        teamIdentifier: String
    ) throws -> [String: any Sendable] {
        guard !declaredEntitlements.isEmpty else {
            return profileEntitlements
        }
        var filtered = profileEntitlements
        for (key, _) in profileEntitlements {
            if let declaredValue = declaredEntitlements[key] {
                if key == "keychain-access-groups" {
                    guard let groups = declaredValue as? [String] else {
                        verboseLog("[SideSign] The app's keychain-access-groups entitlement is not an array of strings.")
                        continue
                    }
                    filtered[key] = try groups.map { group in
                        guard let separator = group.firstIndex(of: ".") else {
                            debugLog("[SideSign] The keychain access group does not contain a Team ID prefix")
                            verboseLog("[SideSign] Group: '\(group)'")
                            throw SignerError.invalidApp(cause: "The keychain access group '\(group)' does not contain a Team ID prefix.")
                        }
                        return teamIdentifier + group[separator...]
                    }
                }
            } else if key != "application-identifier" &&
                      key != "com.apple.developer.team-identifier" &&
                      key != "get-task-allow" &&
                      key != "com.apple.security.application-groups"
            {
                filtered.removeValue(forKey: key)
            }
            // application-groups is exempt from the
            // declared-only filter above: the profile only
            // carries groups assigned to this App ID on the
            // portal (from the app's declared groups, or the
            // host's ensured group), so keeping the profile
            // value is authoritative.
        }
        return filtered
    }
}

public struct AppBundleSigner: CodeSignerAPI, Sendable {
    public let team: Team
    public let keyStore: KeyStore

    private enum SigningTargetType: CustomStringConvertible {
        case mainAppBundleDirectory
        case mainAppExecutable
        case appExtensionBundle(identifier: String)
        case appExtensionExecutable(identifier: String)
        case framework
        case dylib
        case unmatched

        var description: String {
            switch self {
            case .mainAppBundleDirectory:
                return ".mainAppBundleDirectory"
            case .mainAppExecutable:
                return ".mainAppExecutable"
            case .appExtensionBundle(let id):
                return ".appExtensionBundle('\(id)')"
            case .appExtensionExecutable(let id):
                return ".appExtensionExecutable('\(id)')"
            case .framework:
                return ".framework"
            case .dylib:
                return ".dylib"
            case .unmatched:
                return ".unmatched"
            }
        }
    }

    public init(team: Team, keyStore: KeyStore) {
        self.team = team
        self.keyStore = keyStore
    }

    /// Sign a guest `.app` that will run inside the host process.
    /// This is not the sideload path: the guest is validated by
    /// library validation in-process and is bare-signed under the
    /// host bundle identifier with no entitlements and no profile
    /// written into the guest; the host profile only gates the
    /// certificate team. See `GuestBundleSigner` for why `signApp`
    /// cannot be reused here.
    public func signGuestApp(
        at appURL: URL,
        hostBundleIdentifier: String,
        hostProfile: ProvisioningProfile,
        progress: Progress? = nil
    ) throws {
        try GuestBundleSigner(team: team, keyStore: keyStore)
            .signGuestApp(
                at: appURL,
                hostBundleIdentifier: hostBundleIdentifier,
                hostProfile: hostProfile,
                progress: progress
            )
    }

    /// Sign individual Mach-O files (tweak `.dylib` / `.framework`
    /// executables) bare, under the host identity — the same shape
    /// as a guest, because these files load into the host/guest
    /// process under library validation. The previous route ran
    /// CodeSignKit's entitled `CodeSigner.sign` on the lone file:
    /// it reported success, but AMFI rejects that signature shape
    /// at `F_ADDFILESIGS_RETURN` / `F_CHECK_LV` (see
    /// `GuestSignatureBlobs`), so the module checked as unsigned
    /// forever and re-signing never changed anything.
    public func signFiles(
        at fileURLs: [URL],
        hostBundleIdentifier: String,
        hostProfile: ProvisioningProfile,
        progress: Progress? = nil
    ) throws {
        try GuestBundleSigner(team: team, keyStore: keyStore)
            .signLooseFiles(
                at: fileURLs,
                hostBundleIdentifier: hostBundleIdentifier,
                hostProfile: hostProfile,
                progress: progress
            )
    }

    public func signApp(at appURL: URL, provisioningProfiles profiles: [ProvisioningProfile], progress: Progress? = nil) async throws
    {
        debugLog("[SideSign] AppBundleSigner.signApp called")
        verboseLog("[SideSign] URL: \(appURL.path), Profiles: \(profiles.map { "\($0.name) (\($0.bundleIdentifier))" })")

        guard let appBundle = AppBundle(fileURL: appURL) else {
            debugLog("[SideSign] AppBundleSigner.signApp error: Failed to parse AppBundle")
            verboseLog("[SideSign] Path: \(appURL.path)")
            throw SignerError.invalidApp(cause: "Failed to parse AppBundle at \(appURL.path)")
        }

        debugLog("[SideSign] AppBundleSigner.signApp started")
        verboseLog("[SideSign] BundleID: \(appBundle.bundleIdentifier)")

        func profile(for app: AppBundle) -> ProvisioningProfile? {
            for p in profiles where p.bundleIdentifier == app.bundleIdentifier {
                return p
            }
            return profiles.first
        }

        var entitlementsByURL: [URL: String] = [:]

        func prepare(_ app: AppBundle) throws {
            verboseLog("[SideSign] AppBundleSigner.prepare started for: \(app.bundleIdentifier)")

            guard let matchedProfile = profile(for: app) else {
                debugLog("[SideSign] AppBundleSigner.prepare error: Missing provisioning profile")
                verboseLog("[SideSign] BundleID: \(app.bundleIdentifier)")
                throw SignerError.missingProvisioningProfile(bundleIdentifier: app.bundleIdentifier)
            }

            verboseLog("[SideSign] Original profile entitlements: \(matchedProfile.entitlements)")

            // Declared entitlements unreadable (empty) keeps
            // the profile grant wholesale instead of stripping
            // it; see ProfileEntitlementFilter.
            let filteredEntitlements = try ProfileEntitlementFilter.filtered(
                profileEntitlements: matchedProfile.entitlements,
                declaredEntitlements: app.entitlements,
                teamIdentifier: matchedProfile.teamIdentifier
            )

            verboseLog("[SideSign] Filtered entitlements for signing: \(filteredEntitlements)")

            let plist = try PropertyListSerialization.data(
                fromPropertyList: filteredEntitlements,
                format: .xml,
                options: 0
            )

            guard let string = String(data: plist, encoding: .utf8) else {
                debugLog("[SideSign] AppBundleSigner.prepare error: Failed to convert plist data to XML string")
                throw SignerError.unknown(cause: "Failed to convert plist data to XML string")
            }

            verboseLog("[SideSign] Prepared Entitlements XML for \(app.bundleIdentifier):\n\(string)")
            entitlementsByURL[app.fileURL.resolvingSymlinksInPath()] = string

            let profileURL = app.fileURL.appendingPathComponent("embedded.mobileprovision")
            verboseLog("[SideSign] Writing mobileprovision to: \(profileURL.path)")
            try matchedProfile.data.write(to: profileURL)
        }

        do {
            try prepare(appBundle)

            for ext in appBundle.appExtensions {
                verboseLog("[SideSign] Found app extension: \(ext.bundleIdentifier) at \(ext.fileURL.path)")
                try prepare(ext)
            }

            let keyData = try keyStore.exportP12()

            verboseLog("[SideSign] Invoking CodeSigner.sign for appPath: \(appBundle.fileURL.path)")
            try CodeSigner.sign(
                appPath: appBundle.fileURL.path,
                keyData: keyData,
                entitlementProvider: { path in
                    let normPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
                    let appResolved = appBundle.fileURL.resolvingSymlinksInPath()

                    let targetType: SigningTargetType
                    let xml: String

                    if normPath.isEmpty {
                        targetType = .mainAppBundleDirectory
                        xml = entitlementsByURL[appResolved] ?? ""
                    } else {
                        let url: URL = normPath.hasPrefix("/") ? URL(fileURLWithPath: normPath) : appBundle.fileURL.appendingPathComponent(normPath)
                        let resolved = url.resolvingSymlinksInPath()

                        if resolved == appResolved {
                            targetType = .mainAppBundleDirectory
                            xml = entitlementsByURL[appResolved] ?? ""
                        } else if let matchedExt = appBundle.appExtensions.first(where: { ext in
                            let extResolved = ext.fileURL.resolvingSymlinksInPath()
                            return resolved == extResolved ||
                                   resolved.path.hasPrefix(extResolved.path + "/") ||
                                   resolved.lastPathComponent == extResolved.lastPathComponent ||
                                   resolved.deletingPathExtension().lastPathComponent == extResolved.deletingPathExtension().lastPathComponent
                        }) {
                            let extResolved = matchedExt.fileURL.resolvingSymlinksInPath()
                            if resolved == extResolved {
                                targetType = .appExtensionBundle(identifier: matchedExt.bundleIdentifier)
                            } else {
                                targetType = .appExtensionExecutable(identifier: matchedExt.bundleIdentifier)
                            }
                            xml = entitlementsByURL[extResolved] ?? ""
                        } else if resolved.pathExtension.lowercased() == "framework" || resolved.path.contains(".framework") {
                            targetType = .framework
                            xml = ""
                        } else if resolved.pathExtension.lowercased() == "dylib" || resolved.lastPathComponent.hasSuffix(".dylib") {
                            targetType = .dylib
                            xml = ""
                        } else if resolved.deletingLastPathComponent() == appResolved ||
                                  resolved.path.hasPrefix(appResolved.path + "/") {
                            targetType = .mainAppExecutable
                            xml = entitlementsByURL[appResolved] ?? ""
                        } else {
                            targetType = .unmatched
                            xml = ""
                        }
                    }

                    let xmlStatus = xml.isEmpty ? "none" : "present (\(xml.count) bytes)"
                    verboseLog("[SideSign] AppBundleSigner entitlementProvider queried path: '\(path)' [Type: \(targetType)], xml: \(xmlStatus)")
                    return xml
                },
                progress: {
                    progress?.completedUnitCount += 1
                }
            )

            debugLog("[SideSign] AppBundleSigner.signApp completed successfully")
            verboseLog("[SideSign] App URL: \(appURL.path)")
        } catch {
            debugLog("[SideSign] AppBundleSigner.signApp failed with error: \(error)")
            throw error
        }
    }
}
