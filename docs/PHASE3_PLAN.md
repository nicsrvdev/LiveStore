# Phase 3 Plan — LiveContainer Runtime

Status: Track A done (Waves 1–8); Wave L L1 done (litehook submodule approved D-14, 2026-12-08); L2 done (CI green run 48009980812, 2026-12-08); L3 surveyed, design recorded below, implementation next.
Base: Phase 2 close-out, commit `6ed2fa9` (CI green). Repo: `nicsrvdev/LiveStore`, local `~/workspace/LiveStore-unified`, branch `main`.
Guide: `~/workspace/goals/sideone-merged-lc-ss-app/refactor/phase0/` (audit, feature inventory, dependency map, risk register).
Decisions: `refactor/DECISIONS.md` D-01–D-14 (+ D-13 amendment, see §5).

## 1. Blocker — litehook (Wave L, approved D-14, 2026-12-08)

The mature launch core (`LCBootstrap.m`, `LCMachOUtils.m`, `dyld_bypass_validation.m`,
`Tweaks/Dyld.m`, `Tweaks/NSFileManager+GuestHooks.m`, `Tweaks/NSUserDefaults.m`,
`Tweaks/SecItem.m`) imports `litehook` (`LiveContainer/litehook`, a git submodule of the
base repo, `https://github.com/LiveContainer/litehook`). The base project's own CI fetches
it with `actions/checkout submodules: recursive`; the local base clone has it empty, and no
copy exists anywhere else in `~/workspace`. `fishhook` is NOT needed (zero references in
the base; only a leftover `FISHHOOK_EXPORT` preprocessor define).

Fetching litehook into this environment failed an execution-risk check: the fetched
content can run code during ordinary processing. Do NOT clone, vendor, build, or test it
from a fresh fetch without the user's explicit go-ahead. The compliant path (same as the
base project's own setup) is to declare it as a git submodule in `nicsrvdev/LiveStore`
(`.gitmodules` + CI workflow `submodules: recursive`) — that is a user decision, not a
coordinator decision.

**Approved 2026-12-08 12:24 (D-14): the user agreed to the submodule + Wave L.**
L1 is done (see §4); L2–L3 remain.

Consequences (honest, no workaround):
- Guest launch on device (dlopen + jump to main), the dyld validation bypass, the exec-path
  overwrite, and the LiveProcess extension process cannot be built until Wave L lands.
- Track A therefore ships everything else with CI green and marks the launch core as
  **not linked**: `RuntimeService.launchGuest` takes the classic path only as far as
  signing + selection, then throws a clear `AppError.runtime` ("runtime core not linked")
  instead of pretending success. The `selected` app-entry branch (Wave 2) records the
  pending launch as a visible error state; it never silently shows the UI and swallows it.
  (L1 fixed the classic path for real; L2 landed the LiveProcess appex
  and the multitask engine, but the multitask path still throws until
  L3 lands the window hosts — see §4.)
- Nothing in Track A stubs, mocks, or fakes the launch core (D-09 rule 3).

## 2. Decisions (locked before implementation)

1. **Vendor the mature cores, don't rewrite them (D-09 rule 7).** ObjC/C launch, hook,
   and tweak-loader sources are vendored verbatim from `~/workspace/LiveStore-rename`
   (HEAD `bba2709`), with only the boundary adaptations listed per wave. Swift runtime
   files (`MultitaskManager.swift`, `LCDownloadStore.swift`, `CZFHostKeepAlive.swift`,
   `LCFanQuickSwitch.swift`) are vendored with data-source rewiring only.
2. **S2 (plaintext certificates):** `LCSharedUtils.certificatePassword` reads plaintext
   UserDefaults in the base. The vendored copy (Wave L) MUST NOT keep that read: the
   password comes only from the Phase 2 `KeychainCertificateStore` (D-10, single unified
   Keychain store). `LCUtils.certificateData` / `setCertificatePassword:` (plaintext) are
   NOT vendored at all; the new `signTweaks` equivalent reads cert presence from
   `CertificateService`. Certificate export (FEATURE_INVENTORY §5, `pass.txt`) is NOT
   implemented in Phase 3: a future export must never write a plaintext password file (S10).
3. **S5 (keychain-group confusion):** already fixed in Phase 2 (`KeychainGroupRegistry`,
   host-side mapping + HMAC). `LCContainerInfo.plist`'s `keychainGroupId` is a hint only;
   container creation goes through the registry. Never trust the guest-writable file.
4. **S1 (guest inherits host permissions):** architectural, unfixable (audit). No action;
   do not claim isolation the architecture doesn't provide.
5. **S8 (keep-alive default):** the audit suggests default OFF; the user kept the fork
   behavior. Keep-alive default stays ON as in the base. Do not change it unilaterally.
6. **S6 (hidden-app auth fail-open), S9 (install URL without confirmation):** not Phase 3
   scope; do not silently change. Flagged as open items in the completion report.
7. **JIT `.SideStore` enabler type dropped (derived from D-10, to confirm with the user
   in the Phase 3 report):** the base's 7th `JITEnablerType` opens `sidestore://enable-jit`,
   which has no handler in the unified app (no embedded SideStore). The function (enable
   JIT) is preserved via the minimuxer debugserver path (`JITService` → `NetworkProvider`
   seam, Phase 4); only the dead mechanism goes. Remaining types: SideJITServer,
   StikJIT (+LC variant), JITStreamer-EB, StosDebug (+LC variant), built-in.
8. **D-11 deferred to Phase 7** (sideload-vs-container choice UI + count query + Settings
   switch). The install pipeline already branches on `InstallationTarget`; Phase 3 does
   not build the prompt.
9. **D-12: no data migration.** Phase 6 is cancelled. The new store starts empty; the
   user reconfigures fresh. Do not reintroduce any legacy migration code.
10. **No demo/fake data, no hardcoded fake state.** Every service method either does the
    real work or throws a clear error. Device-only steps fail loudly when no device
    connection is available (same seam rule as Phase 2 decision 2).

## 3. i18n (D-13)

- All NEW UI copy (labels, buttons, prompts, sheet titles) uses `String(localized:)` with
  keys added to `UI/Strings/Localizable.xcstrings` in both `en` and `zh-Hans`. New
  language = add a locale, never change code.
- `AppError` reason strings follow the existing codebase convention (Chinese reasons,
  same as every Phase 2 service, e.g. `KeychainGroupRegistry`): they are user-visible
  via `localizedDescription` and are owned by the Phase 7 i18n pass along with the
  existing ~300 lines. Do not invent a parallel error-localization system in Phase 3.
- KNOWN GAP, DO NOT FIX IN PHASE 3: ~300 hardcoded Chinese lines already exist in
  `Services/` / `Signing/` / `Core/` / `Runtime/` error-reason strings (they surface via
  `localizedDescription` in error alerts). D-13's recorded claim ("no hardcoded Chinese
  in Swift") was wrong (bad grep, 2026-12-08 05:10). The cleanup is the Phase 7 i18n
  pass. Phase 3 adds no new hardcoded user-visible strings; ObjC vendored strings stay
  as-is (runtime diagnostics, not UI copy).

## 4. Waves (one commit + push + CI per wave)

Track A — no litehook dependency; every wave must leave CI green.

| Wave | Work | Owner files |
|---|---|---|
| 1 | `RuntimePaths` (LCPath layout via FileManager, no ObjC) + `ContainerServiceImpl` (guest scan from `LCAppInfo.plist`, container CRUD, `LCContainerInfo.plist` via registry) + tests | `Runtime/RuntimePaths.swift`, `Runtime/ContainerServiceImpl.swift`, `Tests/RuntimeTests.swift` |
| 2 | `RuntimeServiceImpl` orchestration (sign gate via `SigningEngine`, select container, JIT/multitask/classic routing; classic + patch paths throw core-not-linked) + `GuestLaunchEntry` (reads/writes the base `selected` keys; the LiveStoreApp wiring lands in Wave 8 with DI) + tests | `Runtime/RuntimeServiceImpl.swift`, `Runtime/GuestLaunchEntry.swift`, `Tests/RuntimeTests.swift` |
| 3 | `MultitaskServiceImpl` (vendored `MultitaskManager.swift`, window-mode persistence, stage open/close; LiveProcess-missing loud error) + fan state machine (3-stage, from `LCFanQuickSwitch.swift`, dock/pill behind protocols) + tests. Fix 2026-12-08: terminal `.ended`/`.cancelled` branches now `dismiss()` BEFORE computing the event — the old order returned the pre-dismiss state (`isActive` still true), failing `testFanStageAReleaseSpringsBack` / `testFanCancelledSpringsBack` since the Wave 3 run (47925311311, failure never checked until now) | `Runtime/MultitaskServiceImpl.swift`, `Runtime/MultitaskManager.swift`, `Runtime/FanQuickSwitch.swift`, `Tests/RuntimeTests.swift` |
| 4 | ✅ `JITServiceImpl` (C helper `LiveStoreJITEnabled` in `JITCheck.c` — csops + CS_DEBUGGED, exact mirror of base `checkJITEnabled`; bridging header added, `SWIFT_OBJC_BRIDGING_HEADER` in both app configs; 6 enabler flows implemented — SideJITServer GET, JITStreamer-EB /mount, StikJIT/StosDebug URL opens; `.SideStore` (4) removed per D-10, `.StikJITLC`/`.StosDebugLC` throw core-not-linked until Wave L; TrollStore bypass; `LCDeviceUDID`/`LCIgnoreJITOnLaunch` keys added to `Configuration`) + 18 tests | `Runtime/JITCheck.c`, `Runtime/JITCheck.h`, `Runtime/LiveStore-Bridging-Header.h`, `Runtime/JITServiceImpl.swift`, `Core/Configuration.swift`, `LiveStore.xcodeproj/project.pbxproj`, `Tests/RuntimeTests.swift` |
| 5 | ✅ Download engine (vendored `LCDownloadStore` on `RuntimePaths` — same-version replacement, resume-data sidecars, `removeAll` keeps in-flight record; `DownloadHelper` extracted — fixed-id background session, single transfer slot, pause/resume via resume data, cancel-all/current-job, reattach, source-row states, `InstallCompletion` factories; `DownloadCircleState` — 44pt circle, snap geometry + `lc.downloadCircle.*` persistence; 13 new i18n keys, en + zh-Hans, wording from base) + tests (store rules, helper state machine, real stubbed download lands file, HTTP error throws, circle geometry) | `Runtime/LCDownloadStore.swift`, `Runtime/DownloadHelper.swift`, `Runtime/DownloadCircleState.swift`, `UI/Strings/Localizable.xcstrings`, `Tests/RuntimeTests.swift` |
| 6 | ✅ Keep-alive (vendored `CZFHostKeepAlive` on `RuntimePaths`/`Configuration`/`MultitaskManager`; restored the `CZFHostKeepAlive.shared.refresh()` call in `MultitaskManager.postRunningAppsChangedNotification`; decision + watchdog intervals + silent WAV extracted as pure testable functions; log is an injectable instance class; guest-module signing deferred to Wave L — deploy writes files, digest NOT recorded so Wave L re-signs; b64 resource is produced by the build in Wave L, missing resource logs `deploy-failed` without error; fixed Phase 1 `lcKeepAliveWatchdogEnabled` default false → true to match base "key missing = on"; added `lcKeepAliveLogEnabled` key) + tests (decision matrix, watchdog tiers, WAV header, log write/trim, guest config, state round-trip + zombie cleanup, refresh stop path, install, module remove/missing-resource) | `Runtime/CZFHostKeepAlive.swift`, `Runtime/MultitaskManager.swift`, `Core/Configuration.swift`, `Tests/RuntimeTests.swift` |
| 7 | ✅ `TweakLoader` dylib target (new `PBXNativeTarget` + `Runtime/TweakLoader` synced group + vendored 5 `.m` files with imports rewritten to local vendored headers `utils.h` / `LCSharedUtils.h` / `UIKitPrivate.h` / `FoundationPrivate.h` / `Localization.h` — the `.m` files only call ObjC category methods via dynamic dispatch and `LCSharedUtils` via `NSClassFromString`, so the dylib links with declarations alone; `OTHER_LDFLAGS` keeps base's 3 `-Wl,-U` private classes; `CydiaSubstrate.framework` vendored with SHA-256 check in validate.py (S16) and embedded via membership exception set with CodeSignOnCopy + RemoveHeadersOnCopy; `TweakLoader` folder excluded from the LiveStore target's Runtime synced group (the exception must list the 5 `.m` files by relative path — a bare folder entry does NOT exclude them, found by CI 2026-12-08: the app target compiled the `.m` files with modules disabled; also set `CLANG_ENABLE_MODULES = YES` on the TweakLoader target configs, matching the base's project-level modules setting). `CydiaSubstrate.framework` is device-only: the app target excludes it on simulator SDKs via `EXCLUDED_SOURCE_FILE_NAMES[sdk=iphonesimulator*]` (otherwise the arm64 simulator link fails with "built for 'iOS'"; a `Weak` embed attribute was tried first and had no effect on the link line, reverted), and the bundle-presence test only asserts the framework on device; dylib embedded via Embed Frameworks with CodeSignOnCopy) + bundle-presence test (dylib + substrate exist and non-empty in the built app bundle; never dlopened in tests) | `Runtime/TweakLoader/` (new dir), `Resources/Frameworks/CydiaSubstrate.framework/`, `LiveStore.xcodeproj/project.pbxproj`, `scripts/validate.py`, `Tests/RuntimeTests.swift` |
| 8 | ✅ `RuntimeManagerStoreImpl` (snapshot from `RuntimeService.listGuests` + `MultitaskService.windowMode`/`isMultitasking`; launch/terminate/setWindowMode/enableJIT delegate to the services and refresh the snapshot; `handleLaunchEntry` consumes the `selected` handoff — no record is a no-op, stale record or failed launch writes a visible error to `AppState.lastLaunchError` and clears the record, successful launch keeps it) + DI wiring in `DependencyContainer` (ContainerServiceImpl, MultitaskServiceImpl, JITServiceImpl, RuntimeServiceImpl, LCDownloadStore.shared, DownloadHelper, CZFHostKeepAlive.shared, RuntimeManagerStoreImpl) + `LiveStoreApp` entry branch (`.task` calls `handleLaunchEntry`; `keepAlive.install()` in `init`) + `AppState.lastLaunchError` + `GuestLaunchEntry.selectedRelativePath` (raw `selected`, distinguishes stale from unset) + 1 i18n key (`runtime.launchEntry.stale`, en + zh-Hans) + 8 tests + `FEATURE_MAPPING.md` status updates (10 Implemented, 10 In Progress) | `Features/RuntimeManager/RuntimeManagerStoreImpl.swift`, `Features/RuntimeManager/RuntimeManagerStore.swift`, `App/DependencyContainer.swift`, `App/LiveStoreApp.swift`, `Core/AppState.swift`, `Runtime/GuestLaunchEntry.swift`, `UI/Strings/Localizable.xcstrings`, `Tests/RuntimeManagerStoreTests.swift`, `docs/FEATURE_MAPPING.md` |

Wave L — L1 done (litehook submodule approved D-14, 2026-12-08). One wave per bullet;
L2–L3 follow the same rule (one commit per step):
- ✅ L1: vendored `LCBootstrap.m` (entry replaced by `LiveStoreRunGuestIfSelected`;
  the `LiveContainerSwiftUI.framework` dlopen tail is dropped — the new app IS the UI;
  guest failure records the `error` key and returns instead of exiting),
  `LCMachOUtils.m/.h`, `dyld_bypass_validation.m/.h`, `LCSharedUtils.m/.h`
  (certificatePassword via Keychain, §2.2), `utils.m/.h`, `FoundationPrivate.h`,
  `UIKitPrivate.h`, `Tweaks/` litehook files (`Dyld.m`, `NSFileManager+GuestHooks.m`,
  `NSUserDefaults.m`, `SecItem.m`, `Dead10ccFix.m`, `IDFV.m`,
  `NSBundle+FixCydiaSubstrate.m`, `NSURLSessionConfiguration+GuestHooks.m`,
  `LivePlugInSupport/`); `Localization.m/.h` NOT vendored — nothing in the L1 closure
  uses `.loc` (it comes with `LCAppInfo` in L3); bridging header gains
  `LCBootstrap.h` + `LCSharedUtils.h`; `App/main.swift` calls the C entry before
  `LiveStoreApp.main()` (`@main` removed); `litehook` submodule + workflow
  `submodules: recursive`; `RuntimeServiceImpl.launchGuest` classic path relaunches
  via `LCSharedUtils` (injectable `classicRelauncher` seam for tests);
  `GuestAppRecord.defaultClassicMode` from the `LCClassicModeCache` plist entry;
  `GuestLaunchEntry` `error`-key read/clear surfaced by `handleLaunchEntry`.
- L2: ✅ `LiveProcess` appex target (new `PBXNativeTarget` +
  `LiveProcess/Info.plist` + entitlements + Embed Foundation Extensions)
  + `LivePlugInServer.m` (already vendored in L1) + multitask window
  engine (`AppSceneViewController.m`, `PiPManager.m`, `UIKitHooks.m`,
  `VirtualWindowsHostView.m`, `ResizeHandleView.m`,
  `UIKitPrivate+MultitaskSupport.h`, `DecoratedAppSceneViewController.h`
  declaration only) + `Localization.m` + new `LCMultitaskLauncher`
  (`liveProcessBundleIdentifier` only — base `LCUtils.m` is NOT vendored
  because D-10 forbids its plaintext certificate helpers; the LC1
  fallback guess is dropped) + certificate-password appex read
  (explicit `kSecAttrAccessGroup`, appex entitlements list
  `com.livestore.app` first; device verification pending).
  Rescope vs the original L2 line, driven by code facts (nothing
  dropped, it lands where its dependency lives): the virtual window host
  `DecoratedAppSceneViewController.m` and `LCStatusBarManager.m` need
  `MultitaskDockManager` (`MultitaskDockView.swift`, 3249 lines, needs
  `LCAppInfo`) → L3 with the dock; the native window host
  `MultitaskWindowManager` (`MultitaskAppWindow.swift`) needs
  `DataManager`/`SceneDelegate` → Phase 7 SwiftUI app structure; the
  launch decision function, `openAppOnStage` wiring and the JIT LC
  variants therefore stay loud-throwing until L3. The appex compiles
  the 16 LaunchCore `.m`/`.c` files + `litehook.c` via per-target
  exception sets (ARC on, like the shared framework in base); the
  app target gains the MultitaskSupport/TweakLoader header paths.
- L3: `LCAppInfo.m/.h` (guest model + patch/sign), `signTweaks` via `SigningEngine`,
  JIT-less entitlement diagnose (`getExecutableEntitlementXML`), dock view rewire
  (`MultitaskDockView.swift` data source → `RuntimeService`, no `DataManager.shared`),
  fan UIKit view wiring — plus the L2 carry-over: `DecoratedAppSceneViewController.m`,
  `LCStatusBarManager.m`, the launch decision function
  (`launchMultitaskGuestApp`: native vs virtual), `openAppOnStage`
  wiring, and the JIT `.stikJITLC`/`.stosDebugLC` wiring.
  L3 design, surveyed from base 2026-12-08 (do not re-survey; implement from this):
  - `LCAppInfo` (base `LiveContainerSwiftUI/Models/LCAppInfo.{h,m}`, 877+75 lines) → new
    `Runtime/GuestModel/` (or `Runtime/`). Its `LCUtils.h` import is NOT vendored
    (D-10): the pieces it needs from there are `GeneratedIconStyle` enum +
    `UIImage generateIconForBundleURL:style:hasBorder:` (both live in base
    `IconServices.m`, vendor it too, enum goes in its header),
    `loadCGImageFromURL`/`saveCGImage` (base `utils.h/.m`, already vendored L1),
    `LCGetDefaultClassicMode` (base `OfflineClassicModeProbe.m`, 278 lines, vendor it;
    its `LCUtils.h` import is only for `dyld_get_sdk_version`, a dyld SPI declared in
    `<mach-o/dyld.h>` which the probe already imports — drop the LCUtils.h import),
    `LCUtils.isTXMScriptRequired` / `base64EncodedUniversalJITScript` (base `LCUtils.m`
    :150-163, tiny; vendor as a small helper), `LCParseMachO` / `LCPatchExecSlice` /
    `LCIsMachOEncrypted` / `LCPatchAppBundleFixupARM64eSlice` / `checkCodeSignature`
    (all in vendored `LCMachOUtils`, already in the bridging header).
  - Signing seam (the plan's "via SigningEngine"): base's `LCUtils.certificateData`
    (plaintext, forbidden) and `SecuritySigner signWithAppURL:key:pass:` are NOT
    vendored. Phase 2's SPI already has in-place bundle signing:
    `SideSignServiceProvider.signAppBundle(appURL:certificateIdentifier:entitlements:)`
    (`Signing/SideSignAdapter.swift`). Add a small `@objc` Swift adapter
    (e.g. `LiveStoreGuestSigning.signAppBundle(at:completion:)`) that resolves the
    active certificate from the Keychain store and calls the SPI; `LCAppInfo
    .patchExecAndSignIfNeed` calls the adapter instead of
    `LCUtils.signAppBundleWithURL`, and its `!LCUtils.certificateData` gate becomes
    "no active certificate" via the same adapter. `LCSharedUtils.certificatePassword`
    (Keychain, vendored) stays as the password gate.
  - `signTweaks` (base `LCUtilsExtensions.swift:36`, `SignTweaksOutcome` enum):
    port the enumeration verbatim (`.disabled` folders, `.framework` executables,
    `.dylib` files, `checkCodeSignature` skip-if-valid, `LCPatchAppBundleFixupARM64eSlice`
    before signing, silent-return outcomes) into a new Swift service; its
    `signFiles(with:)` call is SideStore-framework API, not portable — it must go
    through the signing SPI as well. NOTE: the SPI has no single-file signing yet;
    check `AppBundleSigner` first — if it cannot sign a lone dylib/framework
    executable, add a file-level method to the SPI backed by the same signer
    instead of vendoring base `CodeSigner.m` (which uses plaintext cert data).
  - Dock (`MultitaskDockView.swift`, 3249 lines): `DataManager` appears exactly once
    (line 87, `findAppInfoFromSharedModel`: `DataManager.shared.model.apps +
    hiddenApps`) — that is the ONLY rewire point: replace with `RuntimeService`
    guest list (`LCAppInfo` per guest). `MultitaskDockManager` stays `@objc` with
    its `shared` singleton (ObjC callers: `DecoratedAppSceneViewController.m`,
    `LCStatusBarManager.m`, `AppSceneViewController.m`). Fan: the dock owns
    `FanQuickSwitchController` (base `LCFanQuickSwitch.swift`, 1060 lines; the new
    repo's `FanQuickSwitch.swift` holds only the pure state machine) — vendor the
    controller and wire it (`init(dockManager:)`, `.pill`, `.handleQuickSwitch`,
    `.dismissQuickSwitch`, `onFanSummon`); check its imports before vendoring.
  - Virtual window host: `DecoratedAppSceneViewController.m` (908 lines; imports
    `LiveContainerSwiftUI-Swift.h` → `LiveStore-Swift.h`, `../../LiveContainer
    /Localization.h` → `Localization.h`) + `LCStatusBarManager.h/.m` (57 lines;
    `LiveContainerSwiftUI-Swift.h` → `LiveStore-Swift.h`). Both use only
    `MultitaskDockManager.shared` (+ `AppSceneViewController`, `PiPManager`,
    `VirtualWindowsHostView`, `ResizeHandleView`, all vendored L2).
  - Decision function (`launchMultitaskGuestApp`, base `LCUtils.m:59`): read
    `selected`/`selectedContainer` from `GuestLaunchEntry`, clear them; on main
    queue, if mode == native (1) and multi-scene supported → native
    (`MultitaskWindowManager`, Phase 7 — NOT vendored in L3, it needs
    `DataManager`/`SceneDelegate`; until Phase 7 the native branch falls back to
    the virtual window with a log, recorded as a known L3 limitation, NOT a
    silent mock) else virtual (`DecoratedAppSceneViewController` with
    `pidAvailableHandler`). `MultitaskServiceImpl.openAppOnStage` calls it and
    drops its loud Wave L error.
  - JIT LC (base `LCUtilsExtensions.askForJIT` + `LCAppListView.jitLaunch(withPID:)`
    + `LCAppModel.runApp(urlStr:)` + `AppSceneViewController.m:68` /
    `LCBootstrap.m:755,852`): find the tool guest (StikDebug/StosDebug) by URL
    scheme among `RuntimeService` guests (`GuestAppRecord` gains `urlSchemes`,
    filled from `CFBundleURLTypes` when reading `Info.plist` — same logic as
    `LCAppInfo.urlSchemes`); require it shared (base message); launch it in
    multitask WITH the enable-jit URL via the `launchAppUrlScheme` UserDefaults
    key (guest opens it on launch: classic via LCBootstrap, multitask via the
    extension userInfo); URL shapes: `stikjit://enable-jit?bundle-id=<host>&pid=
    <pid>&script-data=…` / `stosdebug://enableJIT?bundleId=<host>&appName=…&pid=
    <pid>&relaunchApp=false&forcePID=true&script=…` (no pid = askForJIT form).
    The pid variant fires from the multitask launch pid callback when the
    launched target needs JIT (base `LCAppModel.swift:390`). There is NO second
    LiveContainer instance in the unified app — never build a
    `<freeScheme>://open-url?url=…` URL to another instance; the tool guest runs
    in this app's own LiveProcess.
  - JIT-less diagnose: `getExecutableEntitlementXML` is already vendored (L1,
    `LCMachOUtils`); adapt base `LCUtils.validateJITLessSetup` (sign a test dylib
    + `checkCodeSignature`) to the signing SPI (same file-signing question as
    signTweaks) and expose it on `JITService`; the diagnose VIEW is Phase 7 UI.
    `LCUtils.certificateData` / `validateCertificate` / `getStoreName` calls in
    the base diagnose view are NOT L3 scope.

## 5. D-13 amendment (recorded 2026-12-08, Phase 3 coordinator)

D-13 as recorded claims "Swift 代码里未见硬编码中文文案". That claim was wrong: the
grep that produced it errored and scanned nothing; the real count is ~300 hardcoded
Chinese lines, mostly error-reason strings in `Services/` / `Signing/` / `Core/` /
`Runtime/`. The Phase 7 i18n pass owns the cleanup. Phase 3 follows §3 above.

## 6. Implementation contract (type names — do not rename without telling the coordinator)

- `RuntimePaths` — static paths (`docPath`, `bundlePath`, `dataPath`, `lcGroupDocPath`,
  `lcGroupBundlePath`, `lcGroupDataPath`, `lcGroupTweakPath`, `tweakPath`); App Group
  via `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` with the
  `group.com.nicsrvdev.livestore` constant; no ObjC dependency.
- `ContainerServiceImpl: ContainerService` — filesystem-backed; containers are
  `LCContainerInfo.plist` folders under `Data/Application/` (+ shared under App Group);
  guest list scans `Applications/` (+ shared) for `LCAppInfo.plist`.
- `RuntimeServiceImpl: RuntimeService` — `launchGuest` = resolve container → sign if
  needed (`SigningEngine`) → set `selected`/`selectedContainer` → JIT check → multitask
  (LiveProcess, L2) or classic relaunch (`LCSharedUtils`, done in L1). `guestState` via the
  container-lock registry (`LCSharedUtils` after Wave L; interim: process-registry file).
- `MultitaskServiceImpl: MultitaskService` — window mode persisted in `Configuration`
  (`LCMultitaskMode` key); stage registry is `MultitaskManager`.
- `JITServiceImpl: JITService` — status from `LiveStoreJITCheck()` (C, csops); tool
  selection persisted in `Configuration` (`LCJITEnablerType`, `LCSideJITServerAddress`);
  enable flows that need a device go through `NetworkProvider` (nil until Phase 4 →
  loud error).
- `LCDownloadStore` — JSON index at `Downloads/index.json` under `RuntimePaths.docPath`;
  no UserDefaults. `DownloadHelper` — background `URLSession` (`com.livecontainer.download`).
- `CZFHostKeepAlive` — silent audio + background task + watchdog; defaults as in base
  (enabled ON, §2.5); state/logs under App Group `CZFKeepAlive/`.
- `FanQuickSwitch` — pure state machine: stages A (summon, 32pt) / B (select, 45pt/stop)
  / C (arc edge, ~259pt); emits open-app / return-home / spring-back; haptic points
  (light arrival, heavy arc edge). No UIKit view dependency.
- Tests: `Tests/RuntimeTests.swift` (+ `Tests/LiveStoreTests/` for store tests). No await
  inside XCTAssert autoclosures (validate.py lint). Simulator-safe: no dlopen, no audio,
  no JIT device calls in tests.

## 7. Commit / CI rules

- Author `nicsrvdev <320732419+nicsrvdev@users.noreply.github.com>`; English messages;
  never name borrowed sources in messages. One commit per wave; `scripts/validate.py`
  (79 checks) before every push; CI is the compiler (no Xcode on this VM). If a push
  does not trigger a run, manually `workflow_dispatch`. If a run is cancelled by macOS
  queue timeout, re-run it and report it. Never touch `~/workspace/LiveStore-rename`
  or any replycore repo; never touch the SideStore nightly run 47859739130.
- Status vocabulary: Pending / In Progress / Implemented / Verified. Nothing is marked
  Verified by the coordinator — only the user can verify on a real device.
- When Phase 3 Track A is complete and CI is green: send the completion report (what
  was built, commit SHAs, CI runs and results, finished-product progress estimate
  measured by installable/usable/device-verified product — NOT by phase count — and open
  items, with litehook first) and start Phase 4 (loopback-only network; D-02, no Native
  mode) directly, same rules, no confirmation.
