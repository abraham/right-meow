# System Architecture — Living Specification

> **Status:** Living Spec · v1 (Master Blueprint)
> **Scope:** Overall system topology, strict module dependency boundaries, composition root, end-to-end data flows, cross-cutting invariants, and how all sibling specs fit together
> **Related:** All living specs in [§1 Specification Map](#1-specification-map)

---

## 1. Specification Map

This document is the architectural backbone of **Right Meow**. Every subsystem has its own living specification in `docs/`:

| Spec | Owning Layer(s) | Responsibility |
| :--- | :--- | :--- |
| **[architecture.md](./architecture.md)** | System-wide (`RightMeowApp`) | Module DAG, composition root, end-to-end flows, threading & trust boundaries *(this doc)* |
| **[core.md](./core.md)** | `AppCore` | Coordinators (`Auth`, `Workspace`, `Action`, `SyncScheduler`, `Activity`), SWR orchestration, polling, `401` recovery |
| **[prioritization-engine.md](./prioritization-engine.md)** | `Domain` | Canonical task models, deduplication, `Personal`/Org scoping, rule scoring, tie-breakers, focus hysteresis |
| **[github-api.md](./github-api.md)** | `GitHubAPI` | OAuth Device Flow, concurrent GraphQL work searches, conditional REST, Copilot cloud agent APIs, write actions |
| **[github-data-inventory.md](./github-data-inventory.md)** | `GitHubAPI` → `Domain` | Every GitHub data field read, the signal or UI it drives, and its REST/GraphQL availability |
| **[storage.md](./storage.md)** | `Storage` | Keychain secrets, durable `user-state.sqlite`, rebuildable `github-cache.sqlite` + `blobs/`, write-through cache, redaction |
| **[ai.md](./ai.md)** | `AI` | Feature-agnostic tiered model access (Apple Foundation Models / isolated Copilot SDK), 7-stage pipeline, security hardening |
| **[ui.md](./ui.md)** | `UI` (Engineering) | Zero-non-rendering-work `@MainActor`, off-main `DisplaySnapshotBuilder`, exhaustive `AsyncState`/`ActionState`, `Motion` tokens & flourishes |
| **[design.md](./design.md)** | `UI` (Product & UX) | Window geometry, keyboard shortcuts, 14 screens (ASCII wireframes), interaction rules, accessibility & microcopy |
| **[testing.md](./testing.md)** | `Tests` & `Features` | Offline 3-tier test pyramid (`Swift Testing`, headless Cucumber `.feature` specs, lean `XCUITest` smoke) |
| **[ci-cd.md](./ci-cd.md)** | `.github/workflows` | Least-privilege Actions, `gh-actions-lock`, `ci-required` gate, macOS `.app` packaging, Homebrew Cask distribution |
| **[monorepo.md](./monorepo.md)** | Repository-wide | Monorepo topology (`macos/` & `website/` isolation, root `Casks/` invariant, path-aware CI, release/deploy boundaries) |
| **[website.md](./website.md)** | `website/` | Astro static 13-slide lightning-talk website (23 s/slide pacing timer, visual mockups, a11y, Prettier, GitHub Pages CI/CD) |

---

## 2. System Topology & Module Boundaries

Right Meow is organized as a **strict acyclic dependency graph** of Swift modules. Business rules (`Domain`) sit at the center with zero framework or I/O dependencies; infrastructure adapters (`GitHubAPI`, `Storage`, `AI`) sit at the edges behind `Sendable` protocols; `AppCore` orchestrates workflows; `UI` renders pre-built immutable snapshots; `AppComposition` is the testable composition root that wires concrete implementations together and bridges `AppCore` ↔ `UI`; and `RightMeowApp` is the thin executable that picks production or `--uitesting` dependencies and owns app lifecycle.

```text
                       ┌────────────────────────────────────┐
                       │    RightMeowApp (macOS Target)     │
                       │  @main · Scenes · Lifecycle        │
                       │  Prod vs. --uitesting Dependencies │
                       └─────────────────┬──────────────────┘
                                         │
                       ┌─────────────────▼──────────────────┐
                       │           AppComposition           │
                       │  ContainerFactory · AppCoreBridge  │
                       │  IntentTranslator · SnapshotMapper │
                       └───────┬────────────────────┬───────┘
                               │                    │
                ┌──────────────▼───────┐    ┌───────▼──────────────┐
                │          UI          │    │       AppCore        │
                │  Thin SwiftUI Views  │◄──►│  Background Actors & │
                │  @MainActor Stores   │    │  Use-Case Flows      │
                │  Off-Main Snapshots  │    │  (Zero SwiftUI)      │
                │  DesignSystem/Motion │    └──┬───────┬───────┬───┘
                └──────────┬───────────┘       │       │       │
                           │            ┌──────▼──┐ ┌──▼────┐ ┌▼─────────┐
                           │            │GitHubAPI│ │Storage│ │    AI    │
                           │            │REST/GQL │ │SQLite │ │Tier 1 & 2│
                           │            │Auth/Act │ │Keychn │ │Hardened  │
                           │            └────┬────┘ └───┬───┘ └────┬─────┘
                           │                 │          │          │
                           └──────────────┬──┴──────────┴──────────┘
                                          ▼
                            ┌───────────────────────────┐
                            │          Domain           │
                            │  Pure Value Types & Rules │
                            │  AsyncState · Dedupe      │
                            │  Prioritization Engine    │
                            │  (Foundation Only)        │
                            └───────────────────────────┘
```

### Strict Import & Isolation Matrix

| Module | Allowed Imports | Strictly Forbidden | Concurrency Domain |
| :--- | :--- | :--- | :--- |
| **`Domain`** | `Foundation` only | `SwiftUI`, `AppKit`, `URLSession`, `GRDB`, `Security`, `AI` | Pure `Sendable` value types (non-isolated) |
| **`GitHubAPI`** | `Domain`, `Foundation` | `Storage`, `UI`, `AI`, `SwiftUI`, `Keychain` | Background actors / `async` (`HTTPTransport` injected) |
| **`Storage`** | `Domain`, `Foundation`, `GRDB`, `Security` | `GitHubAPI`, `UI`, `AI`, `SwiftUI` | Background `DatabasePool` / actors |
| **`AI`** | `Domain`, `Foundation`, optional `FoundationModels` | `GitHubAPI`, `Storage`, `UI`, `SwiftUI` | Background actors + out-of-process helper (Tier 2) |
| **`AppCore`** | `Domain` + protocol interfaces (`GitHubAPI`, `Storage`, `AI`) | `SwiftUI`, `AppKit`, raw SQL/Keychain/`URLSession` | Background actors & structured concurrency coordinators |
| **`UI`** | `Domain`, `SwiftUI`, `AppKit` (minimal macOS chrome) | `GitHubAPI`, `Storage`, `AI`, raw networking/DB | `@MainActor` rendering stores + non-isolated `DisplaySnapshotBuilder` |
| **`AppComposition`** | All library modules (Composition Root) | Business logic, ranking rules, SwiftUI views | `AppCoreBridge` actor; pure `IntentTranslator` (`UIIntent` → `AppIntent`) & off-main `DisplaySnapshotMapper` (`AppCoreSnapshot` → `AppDisplaySnapshot`) |
| **`RightMeowApp`** | `AppComposition`, `AppCore`, `UI` (+ `TestSupport` and `--uitesting` fixtures only with the opt-in `UITesting` trait) | Business logic, wiring, intent/snapshot translation | App startup, menu commands, graceful shutdown |

**Access levels:** The only product is the `RightMeow` executable. Modules expose cross-module API with `package` (and `package import`), never `public`, so nothing outside this repository can depend on them and their API can change freely. Use `internal`/`private` for everything not used by another module.

---

## 3. End-to-End System Flows

### 3.1 Cold Launch & Stale-While-Revalidate Workspace Sync
Ties together [design.md](./design.md), [ui.md](./ui.md), [storage.md](./storage.md), [github-api.md](./github-api.md), and [prioritization-engine.md](./prioritization-engine.md):

```text
  1. User opens app or switches WorkspaceScope (Personal / Org)
  2. UIStore dispatches WorkspaceIntent.select(scope) to AppCore.WorkspaceCoordinator
  3. Coordinator cancels prior workspace Task & increments monotonic epoch
  4. Storage.loadWorkspaceSnapshot(scope) returns cached entities + snoozes (< 10 ms, off-main)
       ├─ Cache Hit:  Domain ranks -> DisplaySnapshotBuilder (off-main) -> @MainActor commits
       │              AsyncState.success(snapshot, isRefreshing: true)   [zero layout jump]
       └─ Cache Miss: @MainActor commits AsyncState.loading(...)         [shimmer skeleton]
  5. Coordinator launches 3 concurrent GitHubAPI reads (off-main):
       ├─ GraphQL work searches, one concurrent request each (PRs, issues, reviews, mentions + PRHealth)
       ├─ REST GET /notifications (If-Modified-Since + X-Poll-Interval -> 304 free path)
       └─ REST GET /agents/tasks (Copilot cloud agent sessions; 403/404 degrades gracefully)
  6. Every request emits a sanitized APITraceEvent -> ActivityLogStore (500-row redacted cap)
  7. Each completing source updates Storage atomically (applySourceSync / recordSourceNotModified /
     recordSourceFailure), preserving healthy slices & pruning ghosts on complete syncs
  8. Domain deduplicates, enforces Personal/Org scope, scores, & applies focus-stability hysteresis
  9. If #1 PR needs deeper detail (failing check names / comments), lazy-enrich #1 only
 10. DisplaySnapshotBuilder builds Equatable snapshot off-main; if epoch still matches,
     single atomic @MainActor commit updates UIStore (< 2 ms) -> crisp Motion.stateCrossfade
```

### 3.2 In-App GitHub Action & Write-Through Advance
Ties together [design.md](./design.md) (Screens 9–12), [ui.md](./ui.md) (`ActionState`), [github-api.md](./github-api.md) (`GitHubActionClient`), and [storage.md](./storage.md) (write-through mutations):

```text
  1. User triggers action (e.g., Approve PR, Close Issue, Assign to Copilot)
  2. UIStore enters ActionState.confirming (pins Focus Card against background refresh swaps)
  3. User confirms -> ActionState.submitting (duplicate submits blocked)
  4. AppCore.ActionCoordinator executes GitHubActionClient call (off-main, 0 auto-retries)
       ├─ Success:
       │    a. Storage applies immediate write-through CacheMutationPatch + invalidates ETag
       │    b. ActivityLogStore appends redacted action entry
       │    c. UIStore flashes ActionState.succeeded (~140 ms bounce)
       │    d. Domain re-ranks -> off-main snapshot -> Motion.cardSwap glides to next task
       └─ Failure (e.g. HTTP 422 / offline):
            a. Zero cache rows mutated; ActivityLogStore records redacted error
            b. UIStore enters ActionState.failed(error, preservedDraft) — user input stays intact
```

### 3.3 Authentication, Account Isolation & Lifecycle Hygiene
- **Sign-In:** `AuthCoordinator` runs OAuth Device Flow (`POST /login/device/code` → poll `/login/oauth/access_token`) or accepts a user-supplied token (advanced Onboarding option), verifies identity via `GET /user` + `GET /user/orgs`, and persists the session strictly inside `Storage.TokenStore` (non-synced macOS Keychain).
- **Account Switch / Sign-Out:** Clearing or changing `account_login` atomically wipes Keychain, `github-cache.sqlite`, `blobs/`, HTTP validators, and any cached AI outputs so organization-private data never leaks across accounts.
- **App Termination:** `RightMeowApp` gracefully shuts down the optional Tier 2 Copilot SDK helper (`SIGTERM` → `SIGKILL` watchdog) and checkpoints SQLite WAL cleanly.

### 3.4 Optional Fast-Follow AI Execution
- `AppCore` invokes `AI.AIPipelineExecuting` strictly asynchronously on background lanes after deterministic `Domain` results have already rendered.
- `AI` enforces consent/org privacy policy, outbound `SecretScrubber`, nonce-delimited untrusted-data framing, SHA-256 memoization via `Storage`, bounded timeouts/circuit breaking, and strict closed-world output validation before returning `AIExecutionOutcome` ([ai.md](./ai.md)).

---

## 4. Cross-Cutting Invariants

### 4.1 Threading & Main-Thread Discipline
- **Swift 6 strict concurrency** (`-strict-concurrency=complete`) across every target.
- **`@MainActor` is strictly a rendering lane:** Zero networking, SQLite, Keychain, ranking, Markdown parsing, date formatting, or image decoding on the main thread (enforced via debug `assertNotMainThread()` guards and `< 2 ms` commit signposts per [ui.md](./ui.md)).
- **Cancellation-first async orchestration:** Switching workspaces or closing the app cancels in-flight `Task` trees immediately without logging cancellations as errors.

### 4.2 Security & Trust Zones
Right Meow explicitly models three trust zones:
1. **Trusted Local App & Keychain:** Holds OAuth tokens and durable user state (`0600` file permissions, device-only Keychain).
2. **Untrusted External Content (GitHub API Payloads):** Issue bodies, PR titles, comments, and branch names authored by third parties are never trusted as code or model instructions. Sanitized before display/logging and strictly tool-less + schema-validated if ever passed to `AI`.
3. **Isolated Helper Process (Tier 2 Copilot SDK):** Runs out-of-process over framed stdio JSON-RPC with zero ambient tools (`mode: "empty"`), zero shell spawning, auth passed only over private pipes, and idle auto-shutdown.

**Defense-in-Depth Redaction:** Sensitive tokens (`Authorization`, `Bearer`, `gho_`, `ghp_`, `github_pat_`, PEM keys) are prevented from entering `APITraceEvent`, scrubbed before any AI prompt in `SecretScrubber`, and scrubbed again inside `ActivityLogStore` before writing to SQLite.

### 4.3 Unified Observability Bus
Every subsystem feeds the user-visible **Activity Log Sidebar** (`⌘L`, Screen 13 in [design.md](./design.md)) through a single `ActivityEntry` model stored in `user-state.sqlite` (bounded FIFO at 500 redacted rows):
- `GitHubAPI` → HTTP/GraphQL status, `304` cache hits, latency, rate-limit budgets, SSO warnings.
- `AppCore` → User actions (Mark Done, Close, Review, Assign to Copilot, Snooze) and outcomes.
- `Storage` → Cache corruption self-heal or purge events.
- `AI` → Tier, model ID, cache hit/miss, latency, circuit-breaker or validation outcomes (never prompt content).

### 4.4 Failure & Degradation Philosophy
- **Partial API / source failures degrade visibly, never fatally:** A rate-limited `/notifications` endpoint or `403`/`404` on `/agents/tasks` preserves stale cached slices and renders an actionable amber banner while healthy sources stay live.
- **Security & AI validation fail closed:** Any invalid schema, out-of-allowlist identifier, privacy policy denial, or timeout discards AI output and retains deterministic `Domain` behavior.
- **Cache corruption self-heals:** `github-cache.sqlite` and `blobs/` live in `~/Library/Caches/RightMeow/` and can be automatically rebuilt from scratch without losing durable snoozes or settings in `~/Library/Application Support/RightMeow/user-state.sqlite`.

---

## 5. Repository & Build Layout

```text
right-meow/
├── .github/workflows/
│   ├── ci.yml                     # changes -> lint, swift-lint, build-and-test -> ci-required gate
│   ├── release.yml                # Tag build (.app .zip + SHA-256) -> GitHub Release + Cask PR
│   └── actions.lock               # Pinned via `gh actions-lock`, verified in CI lint job
├── Casks/
│   └── right-meow.rb              # Homebrew Cask (must stay at repository root for `brew tap`)
├── macos/                         # Self-contained macOS SwiftPM application (see monorepo.md)
│   ├── .swift-format              # Swift formatting & lint rules
│   ├── Package.swift              # Local Swift targets enforcing strict module import boundaries
│   ├── Package.resolved           # Pinned SwiftPM dependencies
│   ├── Sources/
│   │   ├── Domain/                # Pure models by topic: Auth/, Activity/, Preferences/, Workspace/, Tasks/,
│   │   │                          # Ranking/ (prioritization engine), AI/, State/ (AsyncState, ActionState), Support/
│   │   ├── GitHubAPI/             # Auth, GraphQL work searches, conditional REST, Copilot APIs, actions
│   │   ├── Storage/               # GRDB/SQLite stores, blob LRU cache, Keychain, redacted ActivityLog
│   │   ├── AI/                    # Disabled, Apple Foundation Models, isolated Copilot SDK pipeline
│   │   ├── AppCore/               # Background coordinators, SWR sync, write-through orchestration
│   │   ├── UI/                    # Thin SwiftUI views, @MainActor stores, DisplaySnapshotBuilder, Motion
│   │   ├── AppComposition/        # Composition Root: AppDependencies, AppContainerFactory, AppCoreBridge, translators
│   │   ├── TestSupport/           # Shared test doubles (FakeHTTPTransport, RecordingSystemIO, TestClock, StubGitHubSyncClient,
│   │   │                          # in-memory stores); linked by tests and the UITesting trait, never into release builds
│   │   └── RightMeowApp/          # @main executable: scenes, lifecycle, prod vs. --uitesting dependency selection
│   ├── Features/                  # Living Cucumber Gherkin .feature specifications
│   ├── Tests/
│   │   ├── DomainTests/
│   │   ├── GitHubAPITests/
│   │   ├── StorageTests/
│   │   ├── AITests/
│   │   ├── AppCoreTests/
│   │   ├── UIUnitTests/
│   │   ├── AppCompositionTests/   # UIIntent → AppIntent and AppCoreSnapshot → AppDisplaySnapshot translation
│   │   └── FeatureTests/          # Headless Cucumber runner driving real AppCore vertical slice
│   └── scripts/                   # macOS test, lint, UI smoke, packaging, and Cask helper scripts
├── docs/                          # Living engineering & product specifications (this directory)
└── Makefile                       # Root task runner delegating to macos/ (`make test`, `make features`, ...)
```

---

## 6. Key Architectural Decisions (ADR Summary)

| Decision | Choice | Why |
| :--- | :--- | :--- |
| **Platform & Language** | Native macOS SwiftUI + Swift 6 Concurrency | ProMotion responsiveness, native materials/Keychain, compile-time data-race safety. |
| **Primary Read Strategy** | Concurrent single-search GraphQL requests + Conditional REST (`/notifications`, `/agents/tasks`) | Avoids REST Search's 30 req/min limit and fetches inline `PRHealth`. Searches are not batched into one query because GitHub runs them sequentially and returns `502` past 10 s. `304` costs 0 points. |
| **Persistence Engine** | GRDB/SQLite (WAL) split across `Application Support` vs. `Caches` + SHA-256 `blobs/` | Predictable migrations, concurrent reads, `:memory:` tests, Time Machine exclusion, safe cache rebuild. |
| **Main-Thread Policy** | Pre-formatted `Equatable` `DisplaySnapshot` built off-main | Keeps `@MainActor` commits `< 2 ms` so animations stay locked at 60/120 Hz. |
| **Async UI Modeling** | Exhaustive `AsyncState` (`.initial`, `.loading`, `.success`, `.failure`) + `ActionState` | Eliminates contradictory boolean flags, preserves drafts on errors, standardizes partial warnings. |
| **Prioritization Core** | Pure deterministic max-primary + bounded-additive rules in `Domain` | Instant (`< 5 ms`), explainable badges, works standalone with zero AI dependency. |
| **AI Runtime Isolation** | On-device Apple Foundation Models + out-of-process stdio JSON-RPC Copilot SDK | Zero network for Tier 1; crash isolation, zero tools, & hard killability for Tier 2. |
| **Acceptance Testing** | Headless Cucumber `.feature` specs against `AppCore` + lean `XCUITest` smoke | Full vertical coverage in `< 5 s` with zero Accessibility flakiness. |
| **Distribution & CI** | Homebrew Cask (ad-hoc signed v1) + `ci-required` gate + `gh-actions-lock` | Frictionless install/upgrade with hardened, single-check branch protection. |

---

## 7. Phased Rollout Alignment

1. **v1 MVP (Core Focus Loop):**
   - `Domain` + `GitHubAPI` + `Storage` + `AppCore` + `UI` + `AI` (`DisabledProvider` default).
   - Full rule-based prioritization (issues, authored/assigned PR blockers, review requests, mentions, notifications, Copilot cloud agent sessions), v1 in-app actions (including Copilot delegation), `Personal` vs. Org switcher, toggleable Activity Log sidebar, Cucumber + unit + UI smoke suite, `ci.yml` + `release.yml`, and Homebrew Cask release.
2. **Fast-Follow Phase 2 (Tiered AI Integration):**
   - Plug `AppleFoundationProvider` (Tier 1 on-device) and `CopilotSDKProvider` (Tier 2 isolated helper) into `AI` behind user opt-in and org privacy controls per [ai.md](./ai.md).
3. **Fast-Follow Phase 3 (Signed & Notarized Distribution):**
   - Upgrade `release.yml` with Developer ID signing + Apple `notarytool` stapling and remove quarantine caveats from the Homebrew Cask per [ci-cd.md](./ci-cd.md).

---

## 8. Change Log

- **v1 (2026-12-06):** Initial master living architecture specification tying together all 8 subsystem specs (`prioritization-engine`, `github-api`, `storage`, `ai`, `ui`, `design`, `testing`, and `ci-cd`).
