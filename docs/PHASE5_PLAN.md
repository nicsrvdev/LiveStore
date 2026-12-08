# Phase 5 Plan — Unified Refresh and Automation

Status: in progress (started 2026-12-08). Base: `main` at `8e1deea`
(last confirmed green run `48037140165`, commit `8602386`; rename/CI
commits after it were still queued when this phase started — recheck
before every push, never stack on a red main).
Repo: `nicsrvdev/LiveStore`, local `~/workspace/LiveStore-unified`,
branch `main`, Bundle ID `com.livestore.app`, iOS 17.5+.
Decisions: `refactor/DECISIONS.md` D-01–D-19. Iron rules D-09 apply in
full: no rewriting mature lower layers, no feature loss, no mocks posing
as real features, compile pass ≠ done, device verification in Phase 8
(0 Verified today; finished-product progress still ~10%).

## 1. What "refresh" actually is (verified against the base)

The base refresh operation (`RefreshAppOperation`) never reinstalls and
never re-signs the `.app` binary. A sideloaded refresh is exactly:

1. Fetch fresh provisioning profiles (main app + extensions) from the
   Apple developer portal for the app's resigned bundle IDs.
2. Inject the profile data into the device over the loopback
   (minimuxer `installProvisioningProfile`, bounded retry: only the
   transient `device socket io failed`, max 3 attempts).
3. Update the DB record (`refreshedDate`, `expirationDate` from the new
   profile) and write a refresh-history row.

Anything else — local re-signing, reinstalling the IPA — is not a
refresh and must not be reported as one. The existing
`SigningEngine.refreshApplication` (local re-sign of a staged bundle)
is therefore **not** the sideloaded refresh path; it stays the guest
re-sign primitive (see §2).

Two seams are honestly still open and bound what Phase 5 can prove:

- **No portal session provider.** `PortalSessionProvider` has no
  production implementation (Apple ID login is SigningCenter work, not
  Phase 5). Profile fetch therefore fails explicitly with
  "not signed in" until login lands. No embedded-profile fallback: an
  embedded profile does not extend expiry, so using it would fake a
  refresh.
- **Pairing file / minimuxer core start not wired** (Phase 4 seam).
  Profile injection fails explicitly (`notConnected`) until the
  pairing flow lands.

The pipeline is real end to end; those two steps fail loudly, never
silently succeed (D-09 rule 3).

## 2. Unified pipeline

One `RefreshServiceImpl` (actor) owns every refresh entry point.
Callers (UI store, App Intents, deep links, auto-renew, background)
differ only in the `RefreshMethod` they stamp on the result/history.

- **Sideloaded app** (`InstalledApp.target == .sideloaded`, includes
  LiveStore itself when recorded): DB record → fetch profiles via the
  SideSign adapter SPI (new `fetchProvisioningProfiles` boundary method;
  portal/App-ID logic stays inside the adapter, reusing its existing
  `downloadTeamProfiles` machinery — vendored SideSign is not touched)
  → data-toggle decision (§3) → loopback-ready probe (2 s, fail fast)
  → inject each profile via `NetworkProvider.execute`
  (`installProvisioningProfile`, retry already in the provider) →
  restore data → DB update + history row. Extension bundle IDs come
  from the `InstalledExtension` rows; a sideloaded app with no
  extension rows refreshes its main profile only.
- **Guest app** (`target == .guest`, or a guest bundle found on disk
  with no DB row): re-sign bundle + tweaks through the Phase 2 SPI
  (`SigningEngine.refreshApplication`), honouring `dontSign`. No
  profile injection, no sideload slot, no data toggle. History row
  written the same way.
- **refreshAll**: every active sideloaded app, serially, in
  expiration order (soonest first); one app's failure does not stop
  the rest; the data toggle wraps the whole batch once (profiles are
  fetched for all apps first, then one toggle-off, all injections, one
  toggle-on — the base batch semantics), not once per app. Guests are
  not in refreshAll (base semantics: guests re-sign at launch).
- **Single-flight**: one refresh batch at a time. A second caller
  (manual, intent, auto-renew) joins/queues behind the running batch
  instead of racing it; auto-renew yields to a manual batch (§6).
  Cancellation is cooperative: checked between apps and before
  injection; a cancelled batch still restores cellular data and
  records cancelled history rows for apps not reached.
- **Progress**: one `UnifiedTask` per batch (task grouping), stage
  strings `preparing → fetchingProfiles → togglingDataOff →
  injectingProfiles → togglingDataOn → finishing`; per-app results in
  `RefreshAllResult`. The step-card state model (§5) derives its
  4/6-step sequence from the same mode decision, so card and pipeline
  cannot drift.

## 3. Network-mode decision (fork semantics, preserved exactly)

Decision order at the toggle point, identical to the base
`CellularRefreshManager.turnOffDataIfNeeded` /
`currentRefreshKind`:

1. **Silent ON** → direct in-app refresh, never any toggle, never a
   Shortcuts jump. Wins over everything, including an active workflow
   session (the session is told the refresh proceeds directly so its
   Step does not wait for a toggle that will never come).
2. **Wi-Fi satisfied** → direct, no toggle.
3. **Four-step workflow session active** → the shortcut owns the
   toggle: pipeline suspends at the toggle point, Step reports
   `cellularEnabled == false`; Continue confirms, pipeline injects,
   then suspends again with `cellularEnabled == true`; Continue
   confirms, pipeline finishes. Confirmation timeout 180 s fails the
   refresh explicitly — no fallback to opening Shortcuts while locked.
4. **Override peer set + reachable** → direct in-app refresh
   (independent bypass from Silent; checked after Silent, never
   removed). Override is exclusive: only that IP is probed, an
   unreachable override never silently falls back to auto-discovery.
5. **Otherwise** → Shortcuts jumps: open `TurnOffData`, inject, open
   `TurnOnData` (names from `Configuration`, sanitized as in the base).

Cache-first peer selection and the excluded-peer-IP list live inside
the vendored minimuxer fork (Phase 4) and are reused, not
reimplemented; excluded IPs affect auto-discovery only, never the
override. The four-core health verdict (net/vpn/ping/pairing; ipsec
only when applicable; DDI/JIT display-only) is reported, not a gate:
refresh gates only on the loopback-ready probe right before injection,
exactly like the base.

Data-restore guarantees: `cellularRefreshDataTurnedOff` persisted
mirror is set when data is turned off and cleared only after restore;
failure, cancellation, and timeout paths all restore; a foreground/
boot recovery (`restoreDataIfLeftOff`) covers process death. Data is
never left off silently.

## 4. Automation entry points

App Intents (new `Automation/RefreshIntents.swift`, entities in the
app target; titles localized en + zh-Hans, D-13):

- 「续签全部应用」 Refresh All Apps — the renamed intent, name kept.
- 「开始蜂窝续签」/「继续蜂窝续签」/「结束蜂窝续签」 Begin / Continue /
  Finish Cellular Renewal + Step entity （接续标识 / 开启蜂窝 / 已结束 /
  状态 / 任务标识 / 序号 — same property titles as the base so the
  user's existing shortcut design carries over; shortcuts must be
  re-added under `com.livestore.app`, D-12).
- 「开始Wi-Fi续签」 Begin Wi-Fi Renewal (workflow-channel refresh-all).
- Install IPA intent (file parameter → installation pipeline).
- App Shortcuts provider exposing the above.

The workflow coordinator is new boundary code replicating the base
coordinator semantics (session persisted in the App Group, orphan
session closed as interrupted on process restart, duplicate Continue
confirmations ignored, stale continuation returns a finished Step with
`cellularEnabled == true` so data is restored). It replaces the
simplified in-memory session in `LiveStoreAutomationService`, whose
`cellularEnabled` was permanently `true` — that gap is closed here,
not carried forward.

Deferred, explicitly (not silently dropped): Widget refresh intent
and Legacy `intentdefinition` intents need a widget/Intents extension
target that does not exist yet; they land with the Phase 7 UI/target
work. The `ShortcutAction` service entries stay wired meanwhile.

Notifications (`Automation/RenewalNotifications.swift`): completion
notification from the pipeline (cellular branch), expiry-warning
scheduling from the next certificate expiry, renewal-notification
settings (`isRenewalNotificationEnabled` / mode), foreground
presentation, and tap routing into the app (history/apps) via the
existing deep-link destinations.

## 5. History, step card, store

- `DatabaseStack` gains refresh APIs: installed-app queries (active
  sideloaded list, single record, extension IDs), refresh-result
  recording (update app + insert `RefreshAttempt` in one save),
  history list + latest-attempt header query. Every attempt — success,
  failure, cancelled — writes a row with method and error text.
- Step-card state model (`Features/RefreshCenter/StepProgress.swift`):
  pure value type; sequences download 4 / Wi-Fi & direct refresh 4 /
  jumps refresh 6; toggle steps shown only when a toggle will
  actually happen; kind re-evaluated at the toggle point. Rendering is
  Phase 7; the state layer is complete and tested here.
- `RefreshCenterStoreImpl`: snapshot (health, last result, refreshing,
  history header, current step card), actions delegating to
  `RefreshService` / health service. Wired in `DependencyContainer`;
  `ContentRootView` stops passing `refreshService: nil`.

## 6. Auto-renew and background

- Auto-renew (`Automation/AutoRenewService.swift`) replicates the
  verified base semantics: off by default; interval 1–6 days
  (default 6); checked on cold start and foreground; due when N days
  since last success; never jumps to Shortcuts — if the current mode
  would toggle data (cellular + Silent off + no reachable override, or
  a workflow session), the round is skipped (`skippedNoJumps`), no
  pipeline, no notification, no attempt timestamp, one floating hint
  state for Phase 7 to render; success stamps last-success, failure
  stamps last-attempt with 24 h backoff; yields to a running manual
  batch without stamping anything; once per process trigger.
- Background (`Automation/BackgroundTaskServiceImpl.swift`):
  `BGAppRefreshTask` registration + scheduling when background refresh
  is enabled, `beginBackgroundTask` extended window around a running
  refresh, persisted task-state store (App Group JSON) with
  restore/idempotency per the protocol contract. iOS decides actual
  background timing; nothing here promises a schedule iOS does not
  guarantee. Keep-alive audio/location already exist
  (`CZFHostKeepAlive`) and are not duplicated.

## 7. Vendor vs new-write boundary (D-09)

Vendored / reused as-is, not rewritten: SideSign (portal, profile
download, signing), minimuxer fork (peer selection cache-first,
excluded IPs, profile injection + bounded retry, readiness probe),
Phase 2 signing/installation, Phase 4 loopback provider + health,
`CZFHostKeepAlive`, `Configuration` keys (all refresh keys already
exist; no parallel config).

New boundary code (orchestration only, semantics replicated from the
base fork behaviour): `RefreshServiceImpl`, mode decision,
`CellularDataToggleManager` (shortcut jumps + persisted mirror +
restore), `CellularWorkflowCoordinator`, App Intents, notifications,
auto-renew, background service, step-progress model,
`RefreshCenterStoreImpl`, DatabaseStack refresh APIs, DI wiring.
The base `CellularRefreshManager`/`CellularWorkflowCoordinator` are
not vendored verbatim because they are welded to SideStore globals
(`ConnectionConfig.shared`, `StepProgressCenter.shared`, minimuxer
singletons); their decision logic and state machine are replicated
against the unified interfaces instead.

## 8. Waves

1. **Plan + data layer + pipeline core**: this plan; DatabaseStack
   refresh APIs; adapter SPI profile-fetch boundary;
   `RefreshServiceImpl` (sideloaded/guest/refreshAll, single-flight,
   history, tasks); mode-decision pure type; tests.
2. **Cellular toggle + workflow**: `CellularDataToggleManager`,
   `CellularWorkflowCoordinator` with real toggle suspension;
   automation service rewired to the coordinator; tests.
3. **Intents + notifications + wiring**: App Intents + App Shortcuts,
   renewal notifications (completion/expiry/foreground/tap), DI
   wiring, `ContentRootView` refresh service, i18n keys; tests.
4. **Auto-renew + background + store**: `AutoRenewService`,
   `BackgroundTaskServiceImpl`, step-progress model,
   `RefreshCenterStoreImpl`; FEATURE_MAPPING + PROGRESS updates;
   tests.

Each wave: `scripts/validate.py` fully green before push, one commit
minimum, author nicsrvdev, English message; confirm CI green after
push; failures → authenticated job log first, batch fixes; queue-
timeout cancellations re-run without waiting. New failure classes get
a validate.py regression check. No touching `.github/workflows/`,
vendored protocol strings, or `Runtime/MultitaskSupport/`.

## 9. Acceptance

Implemented (this phase): pipeline, mode decision, toggle + workflow,
intents, notifications, auto-renew, background, history, step-card
state, store — each with unit tests for the pure/orchestration logic
(mode matrix, Step sequence, history round-trip, auto-renew due/skip/
backoff, cancellation restoring data). Device steps use injected
seams in tests; production paths call the real services.

Not Verified (Phase 8, on device): actual profile fetch (needs login
seam), injection over the loopback (needs pairing seam), locked
06:00 workflow, Silent/override on cellular, shortcut jumps, BGTask
timing. FEATURE_MAPPING rows move to Implemented/In Progress only;
nothing is marked Verified.
