# Core Coordinator (`AppCore`) — Living Specification

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** `AppCore` orchestration layer — `AuthCoordinator`, `WorkspaceCoordinator`, `ActionCoordinator`, `SyncScheduler`, `ActivityCoordinator`, lifecycle handling, and mid-session auth recovery
> **Related:** [architecture.md](./architecture.md) · [prioritization-engine.md](./prioritization-engine.md) · [github-api.md](./github-api.md) · [storage.md](./storage.md) · [ai.md](./ai.md) · [ui.md](./ui.md) · [testing.md](./testing.md)

---

## 1. Purpose & Boundaries

`AppCore` is the application's orchestration engine. It connects pure business rules (`Domain`) with infrastructure adapters (`GitHubAPI`, `Storage`, `AI`) and exposes clean, unidirectional intent-handling and state streams to `UI`.

### Boundary Rules
- **Zero UI framework imports:** `AppCore` never imports `SwiftUI` or `AppKit`.
- **Zero `@MainActor` execution:** Every coordinator is a background Swift `actor` (or non-isolated `Sendable` service). All I/O, caching, ranking, and scheduling run off the main thread.
- **Protocol-only dependencies:** `AppCore` depends strictly on `Sendable` protocols (`GitHubAuthProviding`, `GitHubSyncProviding`, `GitHubActionProviding`, `GitHubCacheStore`, `HTTPValidatorStore`, `UserStateStore`, `PreferencesStore`, `ActivityLogStore`, `TokenStore`, `URLOpening`, `ClipboardCopying`, `AIPipelineExecuting`, and `Clock`).
- **Single-entrypoint testability:** Both `AppCoreTests` and the headless Cucumber `TestWorld` ([testing.md](./testing.md)) instantiate the exact same `AppCore` container with in-memory test doubles.

---

## 2. Internal Layout & Coordinator Map

```text
AppCore/
├── Container/
│   └── AppContainer.swift            // Assembles coordinators; +Intents routes AppIntent by area, +StateUpdates merges state
├── AI/
│   └── PipelineTaskAIRefiner.swift   // TaskAIRefining adapter over the AI pipeline
├── Support/
│   └── HTTPValidatorConversions.swift // HTTPValidator <-> HTTPValidatorRecord
├── Coordinators/
│   ├── AuthCoordinator.swift         // Device Flow sign-in, token bootstrap, mid-session 401 recovery, sign-out wipe
│   ├── WorkspaceCoordinator.swift    // Scope selection & epochs; +Sync, +Ranking, +Enrichment, +SyncFailures extensions
│   ├── ActionCoordinator.swift       // ActionState machine, focus pin, GitHub mutations, write-through cache patches
│   ├── SyncScheduler.swift           // Clock-driven polling, wake/foreground debounce, snooze wake checks
│   └── ActivityCoordinator.swift     // Unified trace bus -> ActivityLogStore + on-demand sidebar stream
└── Contracts/
    ├── AppConfiguration.swift        // OAuth client_id, app version, default TTLs (injected by RightMeowApp)
    └── CoreStateStreams.swift        // Sendable state emissions consumed by UI's DisplaySnapshotBuilder
```

---

## 3. Coordinator Specifications

### 3.1 `AuthCoordinator` (Actor)

Owns the authentication lifecycle, OAuth `client_id` configuration, account-switch isolation, and non-destructive `401` recovery.

#### States (`AuthState`)
- `.unknown` → startup bootstrap checking `TokenStore.loadSession()`
- `.signedOut` → renders Onboarding (Screen 1 in [design.md](./design.md))
- `.verifyingDevice(DeviceCodeChallenge, pollStatus: DevicePollStatus)` → active OAuth Device Flow (Screen 2)
- `.signedIn(AuthenticatedUser)` → normal authenticated operation
- `.reauthenticationRequired(previousUser: AuthenticatedUser, reason: AuthFailureReason)` → mid-session `401` / revoked token

#### Key Flows
1. **Startup Bootstrap:** Loads `AuthSession` from `TokenStore` (Keychain). If present, immediately transitions to `.signedIn(session.user)` so `WorkspaceCoordinator` can render cached tasks in `< 10 ms` while validating the token in the background via `GET /user` + `GET /user/orgs`.
2. **OAuth Device Flow:**
   - Uses public `AppConfiguration.oauthClientID` (injected from `Info.plist` / build configuration; Device Flow requires no client secret).
   - Calls `requestDeviceCode()`, emits `.verifyingDevice`, exposes `copyVerificationCode()` (`ClipboardCopying`) and `openVerificationPage()` (`URLOpening`), and runs a cancellable polling task respecting `interval` and `slow_down` (`+5 s`).
   - On approval, calls `fetchAuthenticatedUser` and `fetchOrganizations`, saves to `TokenStore`, and checks for **account switch**: if `newUser.login != previousCachedAccountLogin`, atomically purges `GitHubCacheStore`, `HTTPValidatorStore`, `ArtifactBlobStore`, and session skips before entering `.signedIn`. If any purge fails, sign-in stops (`DevicePollStatus.failed`) **before** the new token is saved, so one account's cached data is never shown to another.
   - **Bring your own token (`signInWithToken`):** From `.signedOut` (or `.reauthenticationRequired`), accepts a user-supplied token (`gh auth token` or a classic personal access token), trims it, and runs the same finalize path (`GET /user` + `GET /user/orgs`, account-switch purge, Keychain save) using the `X-OAuth-Scopes` GitHub reports. A rejected or unverifiable token is never saved: it throws `TokenSignInError`, which `AppContainer` surfaces via `ActionCoordinator.reportLocalFailure` (shown inline on Onboarding). Missing requested scopes (honoring implied scopes such as `project` ⇒ `read:project`) are logged as an Activity Log warning rather than blocking sign-in.
3. **Mid-Session `401 Unauthorized` Recovery (Non-Destructive):**
   - If any background sync or in-app action receives `GitHubAPIError.unauthorized`:
     - Suspends `SyncScheduler`.
     - Transitions to `.reauthenticationRequired(previousUser, reason)` **without** wiping `user-state.sqlite` snoozes, preferences, or an open inline composer draft.
     - Once the user completes Device Flow again: if the **same** account authenticates, resumes syncing immediately (and lets the user click `[ ↻ Retry Submit ]` on any preserved draft); if a **different** account authenticates, performs the full account-switch cache wipe.
4. **Explicit Sign-Out:** Cancels `SyncScheduler` and all in-flight sync tasks, wipes `github-cache.sqlite` + `blobs/` + HTTP validators, calls `TokenStore.clearSession()`, clears session skips, and transitions to `.signedOut`. If the wipe or Keychain removal fails, `signOut()` throws `LocalDataRemovalError`, the user stays signed in, and the failure is shown (never reported as a successful sign-out).
5. **Local write failures are never silent:** Writes that affect correctness, privacy, or what the user sees (snooze/unsnooze, Wake All, Clear Cache, Clear Activity Log, opening links, sign-out) go through `ActionCoordinator.reportLocalFailure`, which logs an Activity Log error and emits `ActionState.failed` (rendered by `ActionFailureBanner` when no sheet owns it). `try?` is reserved for best-effort cache writes (optimistic patches, validators, diagnostics). Likewise, a failed cache or snooze read while ranking never renders as an empty queue: `WorkspaceCoordinator` emits `.failure("Couldn't read cached tasks", previous: lastQueue, retry: .refresh)` and logs an Activity Log error.

---

### 3.2 `WorkspaceCoordinator` (Actor)

Owns workspace selection, Stale-While-Revalidate (SWR) sync orchestration, epoch-based cancellation, prioritization, and focused-#1 lazy enrichment.

#### Responsibilities & Sequence
1. **Workspace Selection (`selectWorkspace(_ scope: WorkspaceScope)`):**
   - Persists selection to `PreferencesStore.lastSelectedWorkspaceScope`.
   - Increments `epoch &+= 1` and cancels any in-flight `syncTask` and `enrichmentTask`.
   - Immediately reads `Storage.loadWorkspaceSnapshot(scope)` + `UserStateStore.activeSnoozes(scope, now: clock.now)`.
   - If cached items exist: runs `TaskPrioritizing.rank(...)` and emits `AsyncState.success(queue, metadata: LoadMetadata(isRefreshing: true, isFromCache: true, ...))`.
   - If cache is empty: emits `AsyncState.loading(statusMessage: "Fetching issues, PRs, notifications, reviews, and Copilot sessions...")`.
   - Launches background revalidation for `epoch`.
2. **Concurrent Source Sync (`TaskGroup` with Isolated Error Handling):**
   - Runs three independent child tasks so a failure in one never cancels siblings:
     1. **GraphQL Work (discover → plan → hydrate)**, per [github-fetch-redesign.md](./github-fetch-redesign.md#3-core-model-discover--plan--hydrate--refresh):
        - `discoverWork(scope, currentUserLogin)` runs the identity-only searches; each search that succeeded replaces its slice's memberships with `NodeCacheStore.applyDiscovery` (a failed search keeps its cached membership).
        - `HydrationPlanner.requests(...)` diffs the discovered nodes against `nodeFetchStates`: new nodes get every tier; a node whose `updatedAt` advanced gets content + volatile; volatile and slow-metadata tiers refetch on `HydrationPolicy` TTLs; a manual refresh forces them. Requests are ordered with direct review requests and the viewer's PRs first.
        - `hydrateWork(requests, ...)` fetches those tiers with `nodes(ids:)` batches, and each batch is written with `upsertNodes` as it lands. On a cold start (no cached items), the queue is re-ranked and published after each batch except the last, so the first card appears before hydration finishes.
     2. **Notifications** (`fetchNotifications(validator)`): respects `next_eligible_at` on background refreshes (manual `[↻]` bypasses soft TTL while still sending `If-Modified-Since`); handles `.notModified` (`304`) cleanly.
     3. **Copilot Cloud Agent Tasks** (`fetchCopilotTasks(scope, validator)`): treats `403`/`404` as an isolated non-fatal source warning in `source_sync_state`.
   - Note: `CancellationError` from a newer workspace switch exits silently without logging an error or mutating `source_sync_state`.
3. **Re-Ranking & Focus Stability:**
   - Queries `ActionCoordinator.isFocusPinned` before emitting updated queue order.
   - If `isFocusPinned == true`: keeps the current focused task pinned at `#1` while updating background counts, warnings, and `#2..N`.
   - If passive background refresh (`trigger == .background`): enforces the `+12` pt hysteresis rule from [prioritization-engine.md](./prioritization-engine.md).
   - If manual refresh (`trigger == .manual`) or post-action advance (`trigger == .postAction`): commits the new top-ranked task immediately.
4. **Focused-#1 Lazy Enrichment:**
   - Whenever the focused `#1` task changes (and is a PR or issue with stale/missing detail), launches a cancellable `enrichmentTask` for `#1` only:
     - One GraphQL request (`fetchFocusedTask`: `FocusedPullRequest` / `FocusedIssue`) for branches, merge state, failing check run names, body, the latest comment (always for PRs, mentions only for issues), and the author/initiator. Avatars are then fetched from GitHub's public avatar hosts.
     - Cached `repo_capabilities` check (`fetchRepoCopilotCapability`) when opening or preparing Copilot delegation.
5. **Fast-Follow AI Hook (Non-Blocking):**
   - After deterministic results are published, optionally dispatches a cancellable background call to `AIPipelineExecuting` (when enabled in `PreferencesStore`), strictly respecting `epoch` and `isFocusPinned`.

---

### 3.3 `ActionCoordinator` (Actor)

Owns the `ActionState` state machine, single-flight mutation safety, write-through cache patching, and local/OS action dispatch.

#### Rules
- **Single-flight lock:** Rejects overlapping `.submitting` requests while an action is already in flight.
- **Focus pin:** Exposes `var isFocusPinned: Bool { state != .idle }` so `WorkspaceCoordinator` never yanks the active Focus Card while the user is confirming, composing, or waiting on an API write.
- **Consequential confirmation gate:** Close/Reopen Issue, Close/Reopen PR, and Assign/Start Copilot Task must enter `.confirming` before `.submitting`.
- **GitHub write flow:**
  1. Transition to `.submitting(label)`.
  2. Invoke `GitHubActionProviding` (0 automatic retries per [github-api.md](./github-api.md)).
  3. On success:
     - Apply immediate `CacheMutationPatch` via `GitHubCacheStore.applyOptimisticPatch` and invalidate matching `HTTPValidatorStore` entries.
     - Append redacted `ActivityEntry` via `ActivityCoordinator`.
     - Increment `ranking_diagnostics` (`acted_count`).
     - Emit `.succeeded(feedback)` and instruct `WorkspaceCoordinator.advanceAfterAction(completedID:)` (bypasses passive hysteresis).
     - Reset to `.idle` once the card swap is dispatched.
  4. On failure:
     - Mutate **zero** cache rows.
     - If `GitHubAPIError.unauthorized`, notify `AuthCoordinator.handleUnauthorized()`.
     - Log redacted error to `ActivityCoordinator`.
     - Transition to `.failed(errorDisplay, preservedDraft: currentDraft)` so the inline composer stays open with user text untouched.
- **Local actions (instant, zero network):**
  - `snooze(task, until)`: commits to `UserStateStore.snooze`, increments `snoozed_count`, triggers immediate `WorkspaceCoordinator` advance, and notifies `SyncScheduler` of the new wake timestamp.
  - `unsnooze(canonicalID)`: removes from `UserStateStore` and triggers immediate local re-rank.
  - `skip(canonicalID)`: adds to `WorkspaceCoordinator`'s ephemeral `skippedIDs`, increments `skipped_count`, and advances immediately.
- **System I/O actions:**
  - `openOnGitHub(url)` / `openSSO(url)` → `URLOpening.openExternalURL(url)` (enforcing `https://`-only scheme).
  - `copyText(value)` → `ClipboardCopying.copyString(value)`.

---

### 3.4 `SyncScheduler` (Actor)

Drives periodic background revalidation and local snooze wakeups without timers leaking or burning battery/rate limits while idle.

#### Scheduling Rules
1. **Injectable `Clock`:** All sleep/wait intervals use a Swift `Clock` (`ContinuousClock` in production, `TestClock` in tests—zero `Timer` or `DispatchQueue.asyncAfter`).
2. **Base Cadence:** Reads `PreferencesStore.autoRefreshIntervalSeconds` (default `60 s`, clamped `[30, 600]`).
3. **Active Copilot Fast-Poll:** When any cached task in the active workspace has `copilotState == .queued || .inProgress`, polls `/agents/tasks` on a tighter `15 s` cadence (subject to `RateLimitTracker`) so `waiting_for_user` / `completed` surfaces promptly.
4. **Cooldown & Sync-Level Backoff:**
   - `WorkspaceCoordinator` persists per-source `next_retry_at` in `source_sync_state` (using server `resetAt` on rate limits, or `30 s → 600 s` exponential backoff on repeated `5xx`/network/GraphQL errors) and skips cooled-down sources on non-manual syncs until eligible.
   - `SyncScheduler` backs off its polling interval exponentially on consecutive full-sync failures (`2^n`, capped at `15 min`), defers ticks and foreground/wake debounced refreshes until `nextEligibleRefreshDate` when every primary source is in cooldown, and resets transient (non-rate-limit) backoff on offline→online recovery.
5. **macOS Lifecycle Gates:**
   - **Pause** automatic ticks on `.didResignActive` (after a `2 min` grace period), system sleep, network offline, or `authState != .signedIn`.
   - **Resume & Refresh** on `.didBecomeActive`, `.didWakeFromSleep`, or `.networkChanged(isOnline: true)` with a **`10 s` debounce** from the last completed refresh so rapid app switching never triggers redundant API bursts.
6. **Volatile Refresh Between Syncs** ([github-fetch-redesign.md §7](./github-fetch-redesign.md#7-volatile-refresh-policy-t2t3)): `WorkspaceCoordinator.nextVolatileRefreshDate()` reports when the earliest cached volatile or slow-metadata tier in the active workspace comes due under `HydrationPolicy` (focused PR every 60 s; viewer PRs with pending checks 2 min; other viewer PRs and live-streamed PRs 10 min; review requests and mentions 15 min; issue blockers 10 min; slow metadata 30 min). If that lands at least `15 s` before the next full sync, the scheduler runs `refreshVolatile()` instead: it re-hydrates only the due nodes from the latest discovery, with no searches and no REST sources. Volatile ticks are at least `30 s` apart, never run during backoff, rate-limit cooldown, or a full sync, and don't push back the full sync (its interval counts from the last full sync). With the default 60 s cadence, every sync covers the TTLs and volatile ticks rarely fire.
7. **Local Snooze Wakeups:** Tracks the earliest `snoozed_until` timestamp for the active workspace; when `clock.now >= earliestWake`, triggers an immediate local-only re-rank (no network required) so snoozed tasks reappear right on time with their wake bump, even while GitHub sync is backed off or rate-limited.

---

### 3.5 `ActivityCoordinator` (Actor)

Centralizes operational telemetry feeding the toggleable Activity Log sidebar (`⌘L`):
- Receives trace callbacks from `GitHubRequestExecutor.traceHandler`, `ActionCoordinator`, `Storage` self-heal warnings, and `AI` `AITraceEvent`s.
- Persists every entry asynchronously to `ActivityLogStore.append(_:)` (which enforces secret redaction and the 500-row FIFO cap).
- Only queries and emits full filtered `ActivityLogSnapshot` updates to `UI` while the sidebar is visible (`isSidebarVisible == true`), publishing only lightweight warning/error badge counts when collapsed.

### 3.6 `EventStreamCoordinator` (Actor)

Manages live GitHub Event Streams SSE subscriptions in `.utility`-priority background tasks for up to the top 5 open pull requests in the active workspace (focused `#1` PR first):
- Probes preview availability once per signed-in session (`GET /event-subscriptions?per_page=1`), staying dormant with zero retries when unavailable (`previewNotEnabled` / `unsupportedHost`).
- Enforces a 45 s idle watchdog per stream, jittered exponential reconnect backoff (`1 s → 30 s`) on `github.stream.end(outcome: "reconnect")`, catch-up refreshes after disconnects, and 1 s per-PR burst debouncing into `WorkspaceCoordinator.refreshPullRequest` (preserving `isFocusPinned` and passive hysteresis). The debounce passes along every event type it coalesced: a PR from the latest discovery re-hydrates only the tiers those events change (volatile; plus content for `head.changed`) in one `nodes(ids:)` request, while any other PR falls back to the full `SinglePullRequestRefresh`.
- Reports connected streams (`connectedTaskIDs()`) to `WorkspaceCoordinator`, whose hydration policy relaxes polling for those PRs to 10 min because their events refresh them.
- Heartbeats reset the idle watchdog internally without publishing UI snapshots; snapshots emit only on real availability, stream membership, connection state, or event timestamp changes.
- Enforces close-before-delete LRU cleanup (cap 10) and sign-out/account-switch/shutdown deletion strictly for Right Meow–created subscriptions (`wasCreated == true`) before the retiring OAuth token is removed or replaced, and pauses/resumes streams alongside macOS active/sleep/display-sleep/screen-lock and `NWPathMonitor` network transitions.

---

## 4. `AppCore` ↔ `UI` Contract

`UI` never calls infrastructure directly; it communicates exclusively through typed intents and `Sendable` state streams:

```swift
package protocol AppCoreDriving: Sendable {
    var authStream: AsyncStream<AuthState> { get }
    var workspaceStream: AsyncStream<WorkspaceCoreState> { get }
    var actionStream: AsyncStream<ActionState> { get }
    var activityStream: AsyncStream<ActivityLogCoreState> { get }

    func start() async
    func handle(_ intent: AppIntent) async
    func handleLifecycle(_ event: AppLifecycleEvent) async
    func shutdown() async
}
```

### Graceful Shutdown (`shutdown()`)
Invoked by `RightMeowAppDelegate.applicationShouldTerminate(_:)` (using `.terminateLater` with a 2 s timeout before replying):
1. Stops `SyncScheduler`, closes active Event Streams sockets, deletes Right Meow-created subscriptions, and cancels active read/enrichment tasks.
2. Awaits completion of any in-flight `Storage` write transaction to avoid torn writes.
3. Signals Tier 2 `AI` `RuntimeSupervisor` (`SIGTERM`) if running.

---

## 5. Verification Strategy (`AppCoreTests`)

All tests run off-main using `:memory:` `Storage`, `MockHTTPTransport`, `TestClock`, and spy `URLOpening` / `ClipboardCopying` doubles:

1. **SWR & Epoch Cancellation:** Switch `Personal` → `acme-org` → `Personal` while `acme-org` hangs → assert `acme-org` is cancelled, late responses are dropped, and zero error entries appear in Activity Log.
2. **Focus Pin & Hysteresis:** Open inline composer (`actionState == .confirming` / `.idle` draft) while a higher-scoring task arrives on background refresh → assert `#1` remains pinned until composer finishes or cancels.
3. **Mid-Session `401` Recovery:** Return HTTP `401` during a PR review submission → assert composer draft is preserved, `user-state.sqlite` snoozes survive intact, `SyncScheduler` pauses, and re-authenticating as the same user resumes seamlessly.
4. **Account-Switch Wipe:** Sign out or re-authenticate as a different GitHub login → assert `github-cache.sqlite`, `blobs/`, and HTTP validators are completely purged before loading the new account.
5. **Write-Through Advance:** Confirm Close Issue / Approve PR / Mark Done / Assign to Copilot → assert optimistic cache patch runs immediately, validator is invalidated, and `#2` becomes `#1` without waiting for a full workspace poll.
6. **Scheduler & Snooze Wake:** Advance `TestClock` past `snoozed_until` → assert snoozed task resurfaces via local re-rank; simulate `.didBecomeActive` twice within `5 s` → assert `10 s` debounce prevents duplicate network fetches; simulate `.didResignActive` + sleep → assert polling pauses.
7. **Sidebar Lazy Emission:** Verify `ActivityCoordinator` persists entries while sidebar is closed without emitting full list snapshots until toggled open.

---

## 6. Change Log

- **v1.1 (2026-12-08):** Added `EventStreamCoordinator` for background live PR SSE streaming (top 5 open PRs, 45 s idle watchdog, burst coalescing, close-before-delete LRU & sign-out subscription cleanup) and `WorkspaceCoordinator.refreshPullRequest`.
- **v1 (2026-12-06):** Initial living specification for `AppCore`, defining `AuthCoordinator`, `WorkspaceCoordinator`, `ActionCoordinator`, `SyncScheduler`, and `ActivityCoordinator`, mid-session `401` recovery, lifecycle/polling rules, graceful shutdown, and verification matrix.
