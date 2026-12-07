# Phase 2 Plan — Signing and Installation

Status: code complete through Wave 7 (commit `db431b6`) + `plist.write`
throwing-API fix; CI pending. Base: Phase 1 skeleton, commit `4372894` (CI green).
Repo: `nicsrvdev/LiveStore`, local `~/workspace/LiveStore-unified`, branch `main`.
Guide: `~/workspace/goals/sideone-merged-lc-ss-app/refactor/phase0/` (audit, feature
inventory, dependency map, data migration plan, risk register).

## Decisions (locked before implementation)

1. **SideSign is vendored, not rewritten.** The old app embeds SideSign
   (`SideStore/Dependencies/SideSign`), a local Swift package providing
   `AppBundleSigner` / `CodeSignerAPI.signApp(at:provisioningProfiles:)`,
   `PKCS12Parser` / `CertificateParser`, `Archive.Reader` / `Writer`
   (libdeflate), and a full `DeveloperPortal` client (account, teams,
   certificates, profiles, App IDs, devices, App Groups). Phase 2 copies it to
   `Packages/SideSign` and builds thin, tested adapters over it. S12 fix at the
   vendor point: the four branch dependencies (CodeSignKit, GSACryptoKit,
   libdeflate, AnisetteKit) are pinned to the exact revisions in its
   `Package.resolved`; swift-crypto stays exact 4.3.1.
2. **Sideloaded device install is a Phase 4 seam, not a Phase 2 cut.**
   The device transfer + installd step runs through minimuxer
   (`MinimuxerApi.installIpa(bundleId:)`) and the device gateway, which the
   refactor guide assigns to Phase 4 (network/device layer). Phase 2 delivers
   the complete local pipeline (receive → parse → check → sign → stage →
   record) plus **guest install end-to-end** (the fully local path), and the
   sideloaded path through sign + stage + record with the device step routed
   via the existing `NetworkProvider.execute` seam. If no device connection is
   available the sideloaded install fails loudly with a clear reason — never a
   silent success, never a fake record.
3. **S3 (zip-slip)**: extraction goes only through `SecureArchive`, which
   validates every entry before writing: no absolute paths, no `..` components,
   no symlinks, destination confined under the target directory via a
   `standardizedFileURL` prefix assertion. SideSign's `Archive.Reader` is the
   extractor; the validation is ours.
4. **S4 (bundle-id traversal)**: bundle IDs are validated once at intake by
   `BundleIDValidator` (whitelist `^[A-Za-z0-9.-]+$`, no `/`, no `..`) and every
   filesystem path derived from a bundle ID is asserted to stay under the apps
   directory. `sanitizeNonACSII()` is not reused — it only filters non-ASCII.
5. **S5 (keychain-group confusion)**: the registry is a mapping table
   (bundleID → keychain group ID) stored in a host-private location inside the
   App Group, injected by the host at guest launch and verified with an HMAC
   under a host-held Keychain key. The old guest-writable
   `LCContainerInfo.plist` value is treated only as a hint. A guest corrupting
   the file cannot forge a valid HMAC; worst case the host re-issues group IDs.
6. **S2 (plaintext certificates)**: certificates live ONLY in the host
   Keychain (`CertificateStore`, access group `TEAM.com.livestore.app`,
   `ThisDeviceOnly`). The old plaintext LC storage (`LCCertificateData` /
   `LCCertificatePassword` in App Group UserDefaults) is never copied as-is:
   migration reads it once, imports the P12 into the Keychain, then deletes
   both plaintext copies. UserDefaults keeps only an "imported" boolean.
7. **No demo/fake data, no hardcoded fake state.** Every placeholder replaced
   in this phase wires to a real service. Portal-dependent methods
   (generate/revoke certificate) use SideSign's DeveloperPortal; if a portal
   call is not coverable they throw a clear error, not a stub.
8. **Database**: Core Data model v2 adds the install/refresh entities (see
   Wave 5). Migration steps move the old SideStore store into the new store
   (scenario A, same bundle ID, in-place). The old `AltStore.xcdatamodeld` is
   vendored read-only as the legacy model for the migration read.

## Waves (one commit + push + CI per wave)

| Wave | Work | Owner files (no other wave touches these) |
|---|---|---|
| 1 | Vendor SideSign to `Packages/SideSign`, pin deps, wire pbxproj | `Packages/SideSign/`, `LiveStore.xcodeproj/project.pbxproj` (coordinator only) |
| 2 | Signing core: `SideSignAdapter` impl, `KeychainCertificateStore`, `CertificateService` impl, `SigningEngine` impl, unit tests | `Signing/SideSignAdapterImpl.swift`, `Signing/KeychainCertificateStore.swift`, `Services/CertificateServiceImpl.swift`, `Services/SigningEngineImpl.swift`, `Tests/SigningTests.swift` |
| 3 | Secure install primitives: `SecureArchive` (S3), `BundleIDValidator` (S4), `KeychainGroupRegistry` (S5), `IPAService` impl, unit tests | `Services/SecureArchive.swift`, `Services/BundleIDValidator.swift`, `Runtime/KeychainGroupRegistry.swift`, `Services/IPAServiceImpl.swift`, `Tests/SecureInstallTests.swift` |
| 4 | `InstallationService` impl (guest end-to-end; sideloaded through sign+stage+record), TaskManager persistence, unit tests | `Services/InstallationServiceImpl.swift`, `Core/PersistentTaskManager.swift`, `Tests/InstallationTests.swift` |
| 5 | Core Data model v2 + migration steps (old store → new store, S2 cert migration) | `Core/Database/LiveStore.xcdatamodeld/`, `Core/Database/LegacyAltStore.xcdatamodeld/` (vendored read-only), `Core/Database/MigrationSteps.swift`, `Core/Database/LegacyStoreReader.swift`, `Tests/MigrationTests.swift` |
| 6 | AutomationService real dispatch, real Install/MyApps/Home views wired to services, real AppIcon | `App/LiveStoreAutomationService.swift`, `Features/*` (real views), `Resources/Assets.xcassets/AppIcon.appiconset/` |
| 7 | Integration: DI wiring + ContentRootView, final validate + CI green | `App/DependencyContainer.swift`, `App/ContentRootView.swift` (coordinator only) |

## Implementation contract (type names — do not rename without telling the coordinator)

- `SideSignAdapterImpl: SideSignServiceProvider` — wraps `AppBundleSigner` + `CertificateParser` + `PKCS12Parser`. (Note: the Phase 1 SPI protocol is actually named `SideSignServiceProvider`, not `SideSignAdapter`; the class keeps the `SideSignAdapterImpl` name.)
- `KeychainCertificateStore: CertificateStore` — SecItem-based, host-only access group.
- `CertificateServiceImpl: CertificateService` — local list/status/import/export/delete/setActive; generate/revoke via `DeveloperPortal`.
- `SigningEngineImpl: SigningEngine` — `signIPA` / `validateCertificate` / `importCertificate` / `refreshApplication` over the adapter + certificate service.
- `SecureArchive` — static `extract(archiveURL:to:)` with per-entry validation.
- `BundleIDValidator` — static `validate(_:) throws`, `sanitizedPathComponent(for:)`.
- `KeychainGroupRegistry` — `groupID(for:bundleID:)`, `register(bundleID:groupID:)`, HMAC verify.
- `IPAServiceImpl: IPAService` — parse via `SecureArchive` + Info.plist read.
- `InstallationServiceImpl: InstallationService` — pipeline `receive → parse → check → sign → install → verify → record`; guest install via file move under the apps directory; sideloaded install stages the signed IPA and calls `NetworkProvider.execute` for the device step.
- `PersistentTaskManager: TaskManager` — JSON persistence in the App Group (`Tasks/`), atomic writes, replaces `InMemoryTaskManager` in DI.
- `LiveStoreAutomationService: AutomationService` — deep links + the 9 `ShortcutAction` cases dispatched to the real services (refresh, install, four-step Begin/Continue/Finish + Step).
- New test files only — never edit the shared `Tests/LiveStoreTests/LiveStoreTests.swift`.

## Rules

- Commits as `nicsrvdev <320732419+nicsrvdev@users.noreply.github.com>`, English messages, feature only, never naming the source project.
- `python3 scripts/validate.py` must stay 78/78 after every wave.
- No Xcode on this VM — CI is the compiler. After each push, update the
  `ci-five-minute-watch` cron to the new run ID.
- If CI cancels on macOS queue timeout, re-run failed jobs and keep going. If
  CI fails on a real error, fetch job logs via the API, fix, push again.
- Do not touch `~/workspace/LiveStore-rename`, any replycore repo, or the
  SideStore nightly run `47859739130` (watched separately).
- Only the coordinator edits `project.pbxproj`, `App/DependencyContainer.swift`,
  and `App/ContentRootView.swift`.

## Acceptance

The app independently completes IPA import, signing and installation (guest
install end-to-end; sideloaded install through sign + stage with the device
step on the Phase 4 seam, per decision 2); `validate.py` green; CI green on the
final commit.
