// GuestSigningBridge.swift — LiveStore Phase 3 Wave L (L3)
//
// @objc bridge from the vendored ObjC guest model (`LCAppInfo`) to the
// Phase 2 signing SPI (`SideSignServiceProvider`). ObjC cannot call the
// async Swift SPI directly, so this class exposes completion-handler
// methods the ObjC adapter (`LCGuestSigningAdapter`) forwards to.
//
// The bridge resolves the certificate the same way `SigningEngineImpl`
// does: the active record from `CertificateService.listCertificates()`
// (its `id` is the serial). It never touches plaintext certificate
// data (D-10): the key material stays inside the Keychain-backed
// `CertificateStore`, reached through the adapter.
//
// Wiring: `DependencyContainer` sets `shared` at startup. Before that
// (or in tests without DI) the adapter fails closed with a clear
// error instead of signing with a missing service.

import Foundation

/// ObjC-visible bridge to the signing SPI for guest launch signing.
@objc public final class GuestSigningBridge: NSObject {

    /// Set by `DependencyContainer` at startup; nil until then.
    /// A computed class property (backed by `_shared`) so the ObjC shim
    /// (`LCGuestSigningAdapter`) can read it: a stored `static var`
    /// without `@objc` is absent from `LiveStore-Swift.h` (run
    /// 48015526178: "property 'shared' not found"), and the computed
    /// form is the unambiguous way to expose it to ObjC.
    @objc public static var shared: GuestSigningBridge? {
        get { _shared }
        set { _shared = newValue }
    }
    private static var _shared: GuestSigningBridge?

    private let adapter: any SideSignServiceProvider
    private let certificateService: any CertificateService

    public init(adapter: any SideSignServiceProvider, certificateService: any CertificateService) {
        self.adapter = adapter
        self.certificateService = certificateService
        super.init()
    }

    /// Whether an active certificate exists (the replacement for base
    /// `LCUtils.certificateData != nil`: presence, not bytes).
    @objc public func hasActiveCertificate(completion: @escaping (Bool) -> Void) {
        Task {
            do {
                let records = try await certificateService.listCertificates()
                completion(records.contains(where: \.isActive))
            } catch {
                completion(false)
            }
        }
    }

    /// Sign a guest `.app` bundle in place with the active certificate
    /// (the replacement for base `LCUtils.signAppBundleWithURL:`).
    ///
    /// Goes through the guest SPI entry, not the sideload one: a guest
    /// signs with the imported certificate plus the host app's own
    /// embedded provisioning profile, with no portal download and no
    /// sign-in requirement (P8-020). The ObjC-facing name stays
    /// `signAppBundleAt:` for `LCGuestSigningAdapter`.
    @objc public func signAppBundle(at appURL: URL, completion: @escaping (Bool, Error?) -> Void) {
        Task {
            do {
                let identifier = try await activeCertificateIdentifier()
                try await adapter.signGuestAppBundle(appURL: appURL, certificateIdentifier: identifier)
                completion(true, nil)
            } catch {
                completion(false, error)
            }
        }
    }

    /// Sign individual Mach-O files with the active certificate
    /// (the replacement for base `LCUtils.signFilesWithURLs:`).
    @objc public func signFiles(at fileURLs: [URL], completion: @escaping (Bool, Error?) -> Void) {
        Task {
            do {
                let identifier = try await activeCertificateIdentifier()
                try await adapter.signFiles(fileURLs: fileURLs, certificateIdentifier: identifier)
                completion(true, nil)
            } catch {
                completion(false, error)
            }
        }
    }

    /// The active certificate's identifier (serial), or a signing error
    /// when there is none.
    private func activeCertificateIdentifier() async throws -> String {
        let records = try await certificateService.listCertificates()
        guard let active = records.first(where: \.isActive) else {
            throw AppError.signing(reason: LocalizedText.string("cert.error.noActive"))
        }
        return active.id
    }
}
