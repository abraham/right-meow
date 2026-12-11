# Testing & Cucumber Feature Specs — Living Specification

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** Automated testing strategy — module unit/slice tests, Cucumber Gherkin BDD feature tests, lean macOS `XCUITest` smoke suite, deterministic doubles, and local test workflow
> **Related:** [architecture.md](./architecture.md) · [design.md](./design.md) · [prioritization-engine.md](./prioritization-engine.md) · [storage.md](./storage.md) · [github-api.md](./github-api.md) · [ui.md](./ui.md) · [ci-cd.md](./ci-cd.md)

---

## 1. Purpose & Testing Philosophy

Right Meow is structured around strict module boundaries (`Domain`, `GitHubAPI`, `Storage`, `AI`, `AppCore`, `UI`) so business logic, API parsing, caching, async state transitions, and user workflows are tested **fast, deterministically, and completely offline**.

### Core Principles
1. **Executable Living Specifications (Cucumber):** End-to-end user journeys and triage rules are authored in standard Gherkin `.feature` files (`Given / When / Then`) and executed against the real `AppCore` + `Domain` + `GitHubAPI` + `Storage` vertical slice on every pull request.
2. **Zero live network calls in automated tests:** All GitHub API traffic is served by `MockHTTPTransport` and sanitized JSON fixtures. All time-sensitive behavior (snoozes, recency decay, rate-limit resets, circuit breakers) uses an injectable `TestClock`—never `Task.sleep`.
3. **Match test depth to boundaries:** Keep exhaustive permutations at the fastest layer (pure `Domain` unit tests and `:memory:` `Storage` tests), express product behaviors in Cucumber feature tests, and keep macOS `XCUITest` strictly lean and high-signal.
4. **Fast feedback & zero-flake discipline:** Unit + Cucumber feature tests must complete in **`< 10 s`** locally. Any flaky test is immediately fixed or quarantined—never ignored via CI re-runs.
5. **Main-thread & concurrency safety enforced in tests:** All test targets compile with Swift 6 strict concurrency (`-strict-concurrency=complete`), and debug `assertNotMainThread()` guards verify zero non-rendering work hits `@MainActor`.

---

## 2. Test Pyramid & Layer Responsibilities

```text
                        ┌─────────────────────────┐
                        │  XCUITest Smoke (5–8)   │  Real macOS .app + --uitesting fixtures
                        ├─────────────────────────┤
                        │   Cucumber Features     │  Gherkin .feature specs driving full
                        │  (Behavior / Vertical)  │  AppCore + Domain + GitHubAPI + Storage
                        ├─────────────────────────┤
                        │   Module Unit & Slice   │  DomainTests · GitHubAPITests ·
                        │  Tests (Swift Testing)  │  StorageTests · AITests · AppCoreTests · UIUnitTests
                        └─────────────────────────┘
```

### 2.1 Module Unit & Slice Tests (`Swift Testing`)

| Target | Primary Coverage | Test Doubles Used |
| :--- | :--- | :--- |
| **`DomainTests`** | Scoring weights, max-primary + bounded-additive math, rule-registry integrity, spec-table sync with signal definitions, deduplication, `Personal` vs. `Org` scope invariant, recency + anti-starvation aging, deterministic tie-breakers, focus hysteresis, AI delta clamping. | None (100% pure value types) |
| **`GitHubAPITests`** | OAuth Device Flow (`slow_down`, `expired_token`, `access_denied`), concurrent GraphQL work-search decoding (incl. one search failing), `PRHealth` (`mergeable == UNKNOWN`), `ETag`/`304`, RFC 8288 `Link` pagination & `isTruncated`, SAML SSO (`X-GitHub-SSO` + GraphQL `FORBIDDEN`), rate limits, Copilot `/agents/tasks` & `suggestedActors`, 0-retry mutation safety, trace token redaction. | `MockHTTPTransport` + JSON fixtures |
| **`StorageTests`** | SQLite/GRDB migrations, WAL concurrency, per-source atomic replacement & ghost-task GC, truncated-sync preservation, partial-failure retention, write-through patches, LRU disk blob eviction, 500-row redacted `activity_log` cap, cache corruption self-healing, account-switch wipe. | `:memory:` SQLite + temp directory |
| **`AITests`** | `DisabledProvider` no-op, prompt-injection framing & closed-world output rejection, outbound `SecretScrubber`, per-org/private-repo privacy gate, deterministic SHA-256 memoization, timeouts/cancellation, circuit breaker state machine, Tier 2 JSON-RPC process supervisor & crash recovery. | `StubModelProvider` + `MockJSONRPCTransport` + `TestClock` |
| **`AppCoreTests`** | `AsyncState` transitions (`.initial` → `.loading` → `.success(refreshing/partialWarnings/empty)` / `.failure(previous)`), per-action `ActionState` (`.confirming` → `.submitting` → `.succeeded` / `.failed` with draft preservation), bring-your-own-token sign-in (rejected tokens never saved, missing-scope warnings), focus pin lock, monotonic epoch cancellation on rapid workspace switches. | `:memory:` `Storage` + `MockHTTPTransport` + `TestClock` |
| **`UIUnitTests`** | `DisplaySnapshotBuilder` off-main execution (`!Thread.isMainThread`), Markdown/date formatting stability, exhaustive `AsyncContentView` state rendering matrix, Reduce Motion `Motion` token fallback. | Static `Domain` fixtures |
| **`AppCompositionTests`** | `IntentTranslator` (`UIIntent` → `AppIntent`, including visible `rejectInvalidRequest` for malformed Copilot delegation submissions) and `DisplaySnapshotMapper` (`AppCoreSnapshot` → `AppDisplaySnapshot`, focused-detail forwarding, `.failure(previous)` preservation). | Static `Domain`/`AppCore` value fixtures |

---

## 3. Cucumber Feature Tests (BDD Living Specs)

### 3.1 Architecture: Full-Stack Headless Gherkin Runner
Cucumber scenarios live in `Features/*.feature` and execute against a fresh, isolated **`TestWorld`** per scenario composed of:
- Real `AppCore` coordinators & state machines
- Real `Domain` deduplicator & prioritization engine
- Real `GitHubAPI` REST/GraphQL clients & mappers over `MockHTTPTransport`
- Real `Storage` (`:memory:` `github-cache.sqlite` + `:memory:` `user-state.sqlite` + temp blob dir)
- Shared doubles from the `TestSupport` target: `FakeHTTPTransport` (queued/handler/fixed responses, records requests), `RecordingSystemIO`, `TestClock`, `CallCounter`, `StubGitHubSyncClient`, and in-memory token/user-state/blob stores. Caches use `GitHubCacheDatabase(inMemory:)`. Add new reusable doubles there instead of redeclaring them per test file.

*Why target `AppCore` rather than driving every Cucumber scenario through macOS `XCUITest`?*
- Tests the real vertical slice (wire JSON decoding → SQLite transactions → ranking rules → `AsyncState`/`ActionState` transitions → redacted Activity Log) in milliseconds.
- Eliminates macOS Accessibility / window-server timing flakiness while keeping `.feature` files readable as executable product documentation.
- Visual rendering, keyboard shortcuts, and window chrome are validated separately by the focused `XCUITest` smoke suite (§4).

### 3.2 Directory Layout & Runner
- **Runner:** `CucumberSwift` (integrating Gherkin `.feature` files directly into `XCTest` / `xcodebuild test` with standard Cucumber JSON report export) or a Swift-native Gherkin parser bridged cleanly into Swift Testing / XCTest.
- **Directory structure:**

```text
Features/
├── auth-device-flow.feature
├── prioritization.feature
├── workspace-switching.feature
├── async-states-and-errors.feature
├── in-app-actions.feature
├── copilot-delegation.feature
└── activity-log.feature

Tests/
├── FeatureTests/
│   ├── FeatureTestRunner.swift        // CucumberSwift / Gherkin test entrypoint
│   ├── Support/
│   │   ├── TestWorld.swift            // Fresh isolated AppCore + Storage + MockHTTPTransport + TestClock
│   │   └── FixtureBuilder.swift       // Fluent builders for PR, Issue, Notification, & Copilot JSON payloads
│   └── Steps/
│       ├── AuthSteps.swift
│       ├── GitHubDataSteps.swift
│       ├── FocusQueueSteps.swift
│       ├── ActionSteps.swift
│       └── ActivityLogSteps.swift
└── Fixtures/                          // Sanitized static REST/GraphQL JSON responses
```

### 3.3 Representative Gherkin Scenarios

#### `Features/prioritization.feature`

```gherkin
@smoke @prioritization
Feature: Prioritizing the next GitHub task
  As a developer triaging GitHub work
  I want the single highest-leverage task surfaced with clear reasons
  So that I can act immediately without scanning notifications

  Background:
    Given I am signed in as "abraham"
    And the current time is "2026-12-06T12:00:00Z"

  Scenario: Copilot waiting for user outranks PR merge conflict and assigned issue
    Given "Personal" contains an open assigned issue #101 "Update README"
    And "Personal" contains an authored PR #418 "Fix org switch race" with a merge conflict
    And "Personal" contains a Copilot cloud agent session in state "waiting_for_user" linked to PR #420
    When I load the "Personal" workspace
    Then the load state should be "success"
    And the focused task should be PR #420
    And the ranking reasons should include "Copilot waiting for you"
    And the next queued task should be PR #418

  Scenario: Deduplicating a PR across multiple GitHub sources preserves all signals
    Given "Personal" contains an authored PR #418 with failing CI checks
    And PR #418 also has an unread direct mention notification
    When I load the "Personal" workspace
    Then the queue should contain 1 task for PR #418
    And the focused task sources should include "authoredPR", "directMention", and "unreadNotification"

  Scenario: Personal workspace strictly excludes organization repositories
    Given "Personal" contains an assigned issue #12 in "abraham/right-meow"
    And organization "acme-org" contains an authored PR #99 with failing CI in "acme-org/api"
    When I load the "Personal" workspace
    Then the focused task should be issue #12
    And the queue should not contain PR #99
```

#### `Features/async-states-and-errors.feature`

```gherkin
@async @resilience
Feature: First-class async states and partial-failure resilience

  Background:
    Given I am signed in as "abraham"

  Scenario: Cached workspace renders immediately while refreshing in background
    Given "acme-org" has cached issue #884 in local storage
    And the GitHub API responds slowly for "acme-org"
    When I switch to workspace "acme-org"
    Then the load state should immediately be "success" with refreshing enabled and focused task issue #884
    When the GitHub API finishes responding with updated PR #892
    Then the load state should be "success" with refreshing disabled

  Scenario: Rate-limited notifications degrade gracefully without blocking healthy sources
    Given "acme-org" has an open review request on PR #700
    And the GitHub notifications endpoint returns HTTP 403 rate limited until "2026-12-06T12:34:00Z"
    When I load the "acme-org" workspace
    Then the load state should be "success" with partial warnings
    And the focused task should be PR #700
    And the partial warning banner should mention "Notifications rate-limited"
    And the activity log should record a warning for "/notifications"

  Scenario: Snoozed task stays hidden until its local timer expires
    Given "Personal" contains assigned issue #101 "Update README"
    When I load the "Personal" workspace
    And I snooze issue #101 for 1 hour
    Then the load state should be "success" with an empty queue
    When 61 minutes elapse
    And I refresh the "Personal" workspace
    Then the focused task should be issue #101
```

#### `Features/in-app-actions.feature` & `Features/copilot-delegation.feature`

```gherkin
@actions @copilot
Feature: Taking GitHub actions and delegating to Copilot in-app

  Background:
    Given I am signed in as "abraham"
    And "acme-org" contains assigned issue #884 in "acme-org/payments"

  Scenario: Assigning an issue to Copilot cloud agent after confirmation
    Given repository "acme-org/payments" lists "copilot-swe-agent" in suggestedActors
    When I open Copilot delegation for issue #884 with base branch "main" and instructions "Add 0-byte payload test"
    And I confirm the Copilot assignment
    Then GitHub receives POST "/repos/acme-org/payments/issues/884/assignees" with assignee "copilot-swe-agent[bot]"
    And the action state transitions "confirming" -> "submitting" -> "succeeded"
    And the activity log records the action with auth tokens redacted

  Scenario: Failed PR review preserves user draft text for retry
    Given "acme-org" has focused PR #418
    And submitting a PR review returns HTTP 422 "Pull request is already closed"
    When I submit a "REQUEST_CHANGES" review with body "Please cancel the prior Task"
    Then the action state should be "failed"
    And the review composer draft should still equal "Please cancel the prior Task"
```

### 3.4 Gherkin Authoring Conventions
- **Declarative product language:** Describe intent and outcomes (`"When I confirm the Copilot assignment"`), never low-level UI mechanics or SQL internals.
- **Strict scenario isolation:** A `Before` hook constructs a brand-new `TestWorld` for every scenario; no shared SQLite databases, static caches, or global clocks.
- **Tag taxonomy:** `@smoke` (critical path; every v1 feature file carries it alongside its domain tags), `@prioritization`, `@workspace`, `@async`, `@resilience`, `@actions`, `@copilot`, `@activity`, `@storage`, `@auth`, `@wip` (in-progress scenarios excluded from release gates until complete).
- **Zero wall-clock sleeps:** All time progression uses `TestClock` (`When 61 minutes elapse`).

---

## 4. UI Smoke Suite (`XCUITest`)

Keep `XCUITest` intentionally small (5–9 high-signal scenarios) so it validates real macOS `.app` wiring without slowing down PRs:
- Build with the opt-in `UITesting` package trait (`swift build --traits UITesting`, done by `macos/scripts/run-ui-smoke.sh`), then launch `RightMeow.app` with `--uitesting --scenario=<name>` to inject a scripted `FakeHTTPTransport`, in-memory storage, and a deterministic pre-seeded auth/cache state. Release builds omit the trait, so the fixtures, smoke driver, and `TestSupport` are not compiled in; `macos/scripts/build-release-app.sh` fails if `--uitesting` code is present.
- **Required smoke scenarios:**
  1. Unauthenticated launch shows Onboarding + scope explanation; clicking Sign In transitions to the Device Flow verification view.
  2. Authenticated launch renders the Focus Card with ranking reasons and primary actions.
  3. Header Workspace Switcher changes between `Personal` and an organization and updates the Focus Card.
  4. `⌘L` / `[☰ Log]` toggles the Activity Log sidebar cleanly.
  5. Inline PR Review / Comment composer preserves typed draft text when a mocked `422` failure returns.
  6. Snooze popover transitions smoothly to the next queued task (or Empty / All Caught Up view).
  7. Copilot delegation sheet renders both available and `suggestedActors`-unavailable fallback states.
  8. Rapid triage (`Skip →` repeated) and `accessibilityReduceMotion` mode remain responsive without blocking input.
  9. Local storage that can't be opened shows the recovery screen (never an in-memory fallback); `Try Again` continues to Onboarding.

---

## 5. Fixture Hygiene, Determinism & Local Commands

### Determinism & Security Rules
- **Offline firewall:** Test targets never construct a live `URLSession` transport; any unregistered endpoint in `MockHTTPTransport` fails the test immediately with the unexpected method + URL.
- **Secret-free fixtures:** `./macos/scripts/check-fixtures-redacted.sh` scans `macos/Tests/` and `macos/Features/` and fails if any real token pattern (`gho_`, `ghp_`, `ghu_`, `github_pat_`, unredacted `Authorization: Bearer`) appears.
- **Report output:** Cucumber runs emit `macos/build/cucumber-report.json` (used by CI artifacts and local inspection) alongside standard `.xcresult` bundles.

### Local Developer Commands

| Command | Scope | Target Runtime |
| :--- | :--- | ---: |
| `make test` | `DomainTests`, `GitHubAPITests`, `StorageTests`, `AITests`, `AppCoreTests`, `UIUnitTests`, `AppCompositionTests` | `< 5 s` |
| `make features` | All Cucumber `macos/Features/*.feature` specs + `macos/build/cucumber-report.json` | `< 5 s` |
| `make ui-smoke` | Build `macos/build/RightMeow.app` + run UI smoke suite (`--uitesting`) | `< 45 s` |
| `make check-fixtures` | Verify zero tokens/secrets in fixtures and valid Gherkin syntax | `< 2 s` |
| `make format-check` | `swift format lint --strict` against `macos/.swift-format` (same check as CI `swift-lint`) | `< 5 s` |
| `make format` | Rewrite Swift sources in place with `swift format` | `< 5 s` |
| `./macos/scripts/bench-graphql.sh --scope org:<name> --runs 3` | Live, read-only GraphQL latency per field profile (cold vs. warm) via the GitHub CLI's token; not run in CI | `~10 min` |
| `./macos/scripts/bench-sync.sh --scope org:<name> [--runs 3] [--verbose]` | Live, read-only check of the sync budgets in [github-fetch-redesign.md §2](./github-fetch-redesign.md#2-goals--budgets), using the app's real `WorkspaceCoordinator` + `GitHubSyncClient` (cold start, then steady-state syncs). Runs the `LiveSyncBenchmarkTests` test, which is skipped unless this script supplies a token; not run in CI |
| `./macos/scripts/bench-updated-at.sh --repo <owner>/<sandbox> --yes` | Live `updatedAt` bump matrix; **writes** to a sandbox repository you own, then cleans up; not run in CI | `~5 min` |

---

## 6. Open Questions & Change Log

### Open Questions to Finalize When Scaffolding
- **Cucumber Swift package selection:** Confirm `CucumberSwift` vs. a thin Swift-native Gherkin parser wrapped in `Swift Testing` (`import Testing`) based on Swift 6 strict-concurrency compatibility at scaffold time.
- **Visual snapshot tests:** Decide whether to add `swift-snapshot-testing` for core `AsyncContentView` states (`.loading`, `.success`, `.success(partialWarnings)`, `.success(empty)`, `.failure`) once the visual design stabilizes.

### Change Log
- **v1 (2026-12-06):** Split out from `testing-and-ci.md` into a dedicated Testing & Cucumber living specification covering the 3-tier offline test pyramid, full-stack headless Cucumber `.feature` specs, `XCUITest` smoke tests, fixture hygiene, and local developer commands.
