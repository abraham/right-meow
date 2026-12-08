# UI Architecture — Living Specification

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** `UI` engineering architecture — thread isolation, unidirectional state flow, first-class async state primitives, design system, snappy motion, and playful flourishes *(distinct from screen inventory & wireframes in [design.md](./design.md))*
> **Related:** [architecture.md](./architecture.md) · [design.md](./design.md) · [prioritization-engine.md](./prioritization-engine.md) · [storage.md](./storage.md) · [testing.md](./testing.md)

---

## 1. Purpose & Core Architectural Pillars

Right Meow is a high-frequency macOS focus tool. Its UI must feel **instantly responsive at 120 Hz ProMotion**, stay calm and transparent across every network or partial-error condition, and bring clean modern craft with subtle, joyful personality.

### Four Non-Negotiable Pillars
1. **Zero non-rendering work on the main thread:** `@MainActor` performs *only* view diffing, layout, animation driving, and forwarding user intents. All I/O, JSON decoding, SQLite queries, ranking, Markdown parsing, image decoding, and formatting happen strictly off-main.
2. **First-class async state everywhere:** Every asynchronous surface renders all four canonical states—**`initial`**, **`loading`**, **`success`** (including non-blocking `refreshing`, `partialWarnings`, and `empty`), and **`failure`** (recoverable with retry and optional stale content)—through shared, exhaustive SwiftUI primitives.
3. **Clean, modern macOS craft:** Native materials, crisp typography, keyboard-first triage, and clear visual hierarchy with zero visual clutter.
4. **Snappy motion & joyful flourishes that never slow you down:** Heavy, expressive SwiftUI animations tuned to fast, interruptible springs (`~120–220 ms`) plus lightweight, playful "Right Meow" micro-delights that automatically honor `accessibilityReduceMotion`.

---

## 2. Main-Thread Isolation & Unidirectional Data Flow

### 2.1 Threading Contract

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  @MainActor (UI Rendering Lane — Budget: < 2 ms per state commit)          │
│                                                                            │
│   SwiftUI Views ──(UserIntent)──► Thin UIStore (@Observable)               │
│        ▲                               │   ▲                               │
│        │ reads Equatable               │   │ single atomic assignment      │
│        │ DisplaySnapshot               │   │ of pre-built DisplaySnapshot  │
└────────┼───────────────────────────────┼───┼───────────────────────────────┘
         │                               │   │
         │                    async fire ▼   │ Sendable snapshot hop
┌────────┴───────────────────────────────┴───┴───────────────────────────────┐
│  Background Execution Lanes (Swift Concurrency Actors / Cooperative Pool)  │
│                                                                            │
│   AppCore Coordinators ──► GitHubAPI / Storage / Domain Ranking / AI       │
│           │                                                                │
│           ▼                                                                │
│   DisplaySnapshotBuilder (nonisolated / background actor)                  │
│     • Markdown -> AttributedString parsing                                 │
│     • Relative date & byte/diff string formatting                          │
│     • Avatar image decoding & downsampling (CGImage)                       │
│     • Badge selection, truncation, & Equatable snapshot construction       │
└────────────────────────────────────────────────────────────────────────────┘
```

### 2.2 Strictly Forbidden on `@MainActor`
The following operations **must never** run on `@MainActor` or inside SwiftUI `body` / view initializers:
- Any `GitHubAPI` networking, `JSONDecoder` / `JSONEncoder`, or GraphQL parsing.
- Any `Storage` SQLite/GRDB query, disk blob read/write, or Keychain call.
- Any `Domain` deduplication, scope filtering, or prioritization scoring.
- Any Markdown-to-`AttributedString` parsing, regex matching, or secret redaction.
- Any image decoding/resizing from raw `Data` (always decode into a sized `CGImage` off-main before passing to `Image(decorative:scale:)`).
- Any `DateFormatter` / `RelativeDateTimeFormatter` allocation or large array sorting/filtering.
- Any `AI` pipeline execution.

### 2.3 Enforcement Mechanisms
1. **Swift 6 Strict Concurrency:** Compile all modules with `-strict-concurrency=complete`. Keep coordinators, `DisplaySnapshotBuilder`, `Domain`, `GitHubAPI`, `Storage`, and `AI` strictly **non-`@MainActor`**.
2. **Debug Main-Thread Assertions:** Every heavy entrypoint (`Storage`, `GitHubAPI`, `Domain` ranking, `DisplaySnapshotBuilder`, image decoder) invokes `assertNotMainThread()` (`dispatchPrecondition(condition: .notOnQueue(.main))` in `DEBUG`) so regressions fail immediately during development and tests.
3. **Pre-Formatted `Equatable` Snapshots:** `UIStore` holds plain, immutable, `Equatable` `DisplaySnapshot` structs. SwiftUI views never compute derived sorting, formatting, or filtering inside `body`.
4. **Epoch / Generation Guard:** Every workspace switch or refresh increments a monotonic `epoch: UInt64` in the background coordinator; stale background completions with `result.epoch < currentEpoch` are dropped before touching `@MainActor`.
5. **Instruments Signposts:** Wrap `DisplaySnapshotBuilder` builds and `@MainActor` commits in `OSSignposter` intervals so Time Profiler immediately flags any commit exceeding `4 ms`.

---

## 3. First-Class Async State System

No screen may rely on ad-hoc booleans (`isLoading`, `hasError`, `items.isEmpty`) that permit contradictory UI states. Every async boundary uses the exhaustive `AsyncState` and `ActionState` types.

### 3.1 Load Lifecycle: `AsyncState<Value, Failure>`

```swift
package struct LoadMetadata: Equatable, Sendable {
    package let isRefreshing: Bool
    package let partialWarnings: [PartialWarning]
    package let lastUpdated: Date?
    package let isFromCache: Bool
}

package struct RetryDescriptor: Equatable, Sendable {
    package let label: String          // e.g. "Try Again", "Re-authenticate"
    package let kind: RetryKind        // .refresh, .reauthenticate, .openSSO(URL)
}

package enum AsyncState<Value: Equatable & Sendable, Failure: Equatable & Sendable>: Equatable, Sendable {
    /// Before the first fetch has started (distinct from loading and empty)
    case initial
    /// First load in flight with no prior snapshot to show
    case loading(statusMessage: String?)
    /// Loaded value available; supports non-blocking refresh, partial warnings, and empty values
    case success(Value, metadata: LoadMetadata)
    /// Load failed; retains optional previous snapshot so cached content can stay usable
    case failure(Failure, previous: Value?, retry: RetryDescriptor)
}
```

#### Explicit Handling of All Four Canonical States

| State | Visual Contract | Interaction Contract |
| :--- | :--- | :--- |
| **`.initial`** | Clean neutral placeholder or intentional pre-fetch prompt (never a false "All caught up" or broken blank box). Automatically transitions to `.loading` on `.task` appear when auto-loaded. | Safe to trigger initial fetch once; idempotent if `.task` re-fires. |
| **`.loading`** | Structural shimmer skeleton matching the final card geometry to eliminate layout jump on arrival. | Workspace switcher and Activity Log toggle remain immediately interactive; switching cancels in-flight load. |
| **`.success(value, meta)`** | Renders `value` (or a dedicated `empty` celebration view when `value.isEmpty`). When `meta.isRefreshing == true`, animates only a subtle header progress indicator—**never** hides or flashes the active card. When `meta.partialWarnings` is non-empty, slides in a dismissible warning banner above the card. | Full triage & keyboard shortcuts enabled. |
| **`.failure(error, previous, retry)`** | If `previous == nil`: renders a clear, calm recovery view with exact HTTP/SSO reason, primary retry button, and shortcut to Activity Log. If `previous != nil`: preserves `previous` content on screen and elevates an inline recoverable error banner with one-click retry. | Retry dispatches cleanly back to `.loading` (if no previous) or `.success(previous, isRefreshing: true)`. |

### 3.2 Reusable SwiftUI Container: `AsyncContentView`

Every async feature composes its view through one standardized generic primitive so no state can ever be forgotten:

```swift
package struct AsyncContentView<
    Value: Equatable & Sendable,
    Failure: Equatable & Sendable,
    InitialContent: View,
    LoadingContent: View,
    SuccessContent: View,
    FailureContent: View
>: View {
    let state: AsyncState<Value, Failure>
    let initial: () -> InitialContent
    let loading: (String?) -> LoadingContent
    let success: (Value, LoadMetadata) -> SuccessContent
    let failure: (Failure, Value?, RetryDescriptor) -> FailureContent
    // Exhaustive switch with standardized Motion.crossfade transitions
    // and Reduce Motion awareness built in once for the entire app.
}
```

### 3.3 Per-Action Lifecycle: `ActionState`

Every in-app GitHub action (Comment, Approve, Request Changes, Close/Reopen, Mark Done, Assign to Copilot, Snooze) is driven by an explicit `ActionState`:

```swift
package enum ActionState: Equatable, Sendable {
    case idle
    case confirming(ConfirmationDescriptor)
    case submitting(label: String)
    case succeeded(SuccessFeedback)       // brief micro-flourish (~180 ms) before advancing
    case failed(ActionErrorDisplay, preservedDraft: String?)
}
```

- **Draft preservation invariant:** Transitioning `.submitting` → `.failed` **never** dismisses an inline composer or clears user text.
- **Focus pin invariant:** While `actionState != .idle`, the active task card stays pinned even if a background refresh finishes with new data.
- **Double-submit guard:** Controls tied to an active `.submitting` state morph cleanly into a compact inline progress state and reject duplicate triggers.

---

## 4. Clean, Modern macOS Visual System

### 4.1 Design Language
- **Native macOS chrome:** Full-height unified toolbar header (`windowToolbarStyle(.unified)`), translucent sidebar materials (`.regularMaterial`), subtle `1 px` hairline separators, and adaptive Light & Dark Mode color tokens.
- **Typographic clarity:**
  - Task titles: crisp system sans (`SF Pro`, medium/semibold, tight leading, max 2–3 lines with smooth expansion).
  - Metadata & technical badges: `SF Mono` (`monospacedDigit()` on counters, latencies, PR `#418`, branch names, HTTP status codes) so numbers never jitter horizontally as they update.
- **Semantic color & symbol discipline:**
  - Use **SF Symbols** with `.hierarchical` / `.palette` rendering and dynamic symbol effects.
  - Reserve saturated accents strictly for meaning:
    - **Blocker / Failing CI / Merge Conflict:** Coral Red
    - **Copilot Cloud Agent (`waiting_for_user` / delegation):** Electric Indigo/Violet accent
    - **Ready to Merge / Succeeded / Caught Up:** Emerald Green
    - **Rate Limit / SSO / Stale Warning:** Warm Amber
    - **Neutral Surface / Secondary Metadata:** Native macOS semantic fills & secondary labels
- **Keyboard-first ergonomics:** Every primary focus action has a single-key or `⌘`-key shortcut (suppressed automatically while any text field has focus) with subtle hover/keycap hints.
- The authenticated shell remains focusable for shortcut routing, but disables its container focus effect to avoid a window-sized ring over content. Interactive controls retain their native focus indicators.

---

## 5. Snappy Motion System & Fun Flourishes

Animations are a signature part of Right Meow—expressive and tactile, yet calibrated so they **accelerate** perceived speed and **never** make rapid triage wait.

### 5.1 Centralized `Motion` Tokens

All animations reference a single `Motion` enum (zero ad-hoc durations scattered across views):

```swift
package enum Motion {
    /// Micro-interactions: pill hover, toggle flip, button state morph (~140 ms)
    package static let snap = Animation.spring(duration: 0.14, bounce: 0.16)
    /// Focus card transitions on Complete / Skip / Snooze (~180 ms, interruptible)
    package static let cardSwap = Animation.spring(duration: 0.18, bounce: 0.12)
    /// Structural panels: Activity Log sidebar & inline composer reveal (~190 ms)
    package static let drawer = Animation.spring(duration: 0.19, bounce: 0.08)
    /// AsyncState lifecycle crossfades: loading -> success / failure (~130 ms)
    package static let stateCrossfade = Animation.easeOut(duration: 0.13)
    /// Celebratory flourish settle (non-blocking, interruptible, <= 240 ms)
    package static let flourish = Animation.spring(duration: 0.24, bounce: 0.28)
    /// Reduce Motion fallback
    package static let reduced = Animation.easeOut(duration: 0.10)
}
```

### 5.2 Motion Rules
1. **Always interruptible:** Use value-driven SwiftUI springs (`withAnimation(Motion.cardSwap)`), never blocking `Task.sleep` animation delays before accepting the next click or keystroke. Pressing `Skip →` three times in 300 ms smoothly retargets through three cards without dropping a single input.
2. **GPU-composited properties only:** Animate `opacity`, `scaleEffect`, `offset`, `matchedGeometryEffect`, and SF Symbol effects—avoid animating layout-thrashing font sizes or heavy blur radii every frame.
3. **Automatic Reduce Motion compliance:** Provide a `MotionEnvironment` helper (`@Environment(\.accessibilityReduceMotion)`) that automatically substitutes `Motion.reduced` opacity fades and disables card slides, bounces, and skeleton shimmers.

### 5.3 Tasteful "Right Meow" Fun Flourishes
Personality lives in lightweight, non-blocking micro-moments that reward clearing work:
- **Cat mascot micro-expressions (Onboarding & Inbox Zero):** Minimal geometric cat mark (`/\_/\`) with an occasional gentle ear twitch or happy blink on "All caught up" (static under Reduce Motion).
- **Satisfying task-clear transition:** Completing, approving, or marking a task done triggers a crisp checkmark SF Symbol `.bounce` morph (~140 ms) + directional spring glide as the next card slides smoothly into focus.
- **Rolling counters:** Queue counts (`1 of 14`), elapsed sync timers, and Activity Log counts use `.contentTransition(.numericText())` for liquid-smooth digit rolls.
- **Copilot presence shimmer:** Tasks in `waiting_for_user` or active delegation display a subtle, calm violet symbol pulse (`.symbolEffect(.pulse)`) rather than jarring flashing indicators.
- **Tactile card micro-tilt on Skip / Snooze:** Skipping glides the card gently off to the left with slight scale-down (`0.97`); snoozing tucks the card softly downward into the clock icon; a new incoming #1 task springs cleanly up from `0.98` scale.
- **Inbox Zero micro-celebration:** Reaching `.success(empty)` plays a brief, subtle radial sparkle burst around the checkmark / cat mark (~220 ms, pure SwiftUI `Canvas`/SF Symbols, zero main-thread timer) before settling into a serene empty state.

---

## 6. Module Structure (`UI` Target)

```text
UI/
├── Stores/
│   ├── WorkspaceUIStore.swift         // @MainActor @Observable: holds AsyncState<FocusQueueSnapshot, UIError>
│   ├── ActionUIStore.swift            // @MainActor @Observable: holds ActionState & composer draft
│   ├── ActivityLogUIStore.swift       // @MainActor @Observable: holds AsyncState<ActivityLogSnapshot, UIError>
│   └── AuthUIStore.swift              // @MainActor @Observable: holds AuthViewState
├── Snapshots/
│   ├── FocusQueueSnapshot.swift       // Immutable Equatable Sendable display models
│   ├── FocusCardSnapshot.swift        // Pre-parsed AttributedString, formatted dates, badges, decoded avatars
│   ├── ActivityLogSnapshot.swift      // Pre-formatted timestamps, latencies, badges
│   └── DisplaySnapshotBuilder.swift   // Strictly non-@MainActor mapper: Domain -> DisplaySnapshots
├── DesignSystem/
│   ├── Theme.swift                    // Adaptive semantic colors, radii, spacing, hairline styles
│   ├── Motion.swift                   // Snappy spring tokens + Reduce Motion environment helper
│   ├── Typography.swift               // SF Pro / SF Mono styles + monospacedDigit helpers
│   └── Flourishes/
│       ├── CatMascotView.swift        // Minimal animated /\_/\ mark (Onboarding & Inbox Zero)
│       ├── ShimmerModifier.swift      // Lightweight GPU shimmer for .loading skeletons
│       └── CompletionBurstView.swift  // Brief non-blocking celebration sparkle
├── Primitives/
│   ├── AsyncContentView.swift         // Exhaustive .initial / .loading / .success / .failure container
│   ├── ActionStateButton.swift        // Morphing idle / submitting / succeeded button
│   ├── PartialWarningBanner.swift     // Dismissible rate-limit / SSO degraded-state banner
│   ├── ErrorRecoveryView.swift        // Calm fatal-error card with retry & Activity Log action
│   └── FocusCardSkeletonView.swift    // Geometry-matched loading skeleton
├── Features/                          // Thin SwiftUI views (no business logic, no I/O)
│   ├── Auth/
│   ├── Focus/
│   ├── Actions/
│   ├── WorkspaceSwitcher/
│   ├── ActivitySidebar/
│   └── Settings/
└── Previews/
    └── SnapshotFixtures.swift         // Deterministic fixtures for every AsyncState & ActionState
```

---

## 7. Performance Budgets & Verification Strategy

### 7.1 Budgets
- **Main-thread commit latency:** `< 2 ms` p95 (`< 4 ms` hard cap) for publishing any `DisplaySnapshot`.
- **Frame rate:** Smooth `60 / 120 fps` during card swaps, sidebar slide-in, and skeleton crossfades (zero dropped frames in Instruments Core Animation / SwiftUI profiler).
- **Input-to-animation latency:** `< 16 ms` from keypress or click to first animated frame.
- **Zero main-thread I/O violations:** Zero `MainThreadGuard` assertion hits across the entire test suite and manual Instruments runs.

### 7.2 Test Coverage (`UITests` & `UIUnitTests`)
1. **Off-main snapshot builder tests:** Execute `DisplaySnapshotBuilder` on a detached task and assert `!Thread.isMainThread`, correct Markdown/date formatting, and deterministic `Equatable` stability.
2. **Exhaustive `AsyncState` rendering matrix:** Verify `AsyncContentView` renders distinct, valid hierarchies for `.initial`, `.loading`, `.success` (populated, empty, refreshing, partial warnings), and `.failure` (with and without `previous` snapshot).
3. **`ActionState` & focus-pin tests:** Verify `.submitting` disables duplicate submits, `.failed` retains composer draft text, and background refreshes never swap the focused card while `actionState != .idle`.
4. **Epoch cancellation tests:** Simulate rapid workspace switches (`Personal` → `acme-org` → `Personal`) with out-of-order delayed responses and assert stale snapshots are ignored before `@MainActor` commit.
5. **Reduce Motion & `XCUITest` smoke tests:** Verify all critical user flows work identically with `accessibilityReduceMotion = true` and under rapid repeated keypresses (cross-referenced with [testing.md](./testing.md)).

---

## 8. Open Questions & Change Log

### Open Questions to Finalize During Implementation
- **macOS visual materials:** Targeting macOS 26+ (Tahoe / current macOS 27) enables native Liquid Glass materials across the deployment target while keeping clean fallback contrast under macOS Reduce Transparency.
- **Sound / Haptic micro-feedback:** Decide whether to include optional subtle macOS trackpad haptics (`NSHapticFeedbackManager.defaultPerformer.perform(.alignment, ...)`) on task completion / skip, gated by a Settings toggle.
- **Custom Markdown renderer scope:** Decide whether Apple's built-in `AttributedString(markdown:)` (executed strictly off-main in `DisplaySnapshotBuilder`) covers v1 PR/issue snippets or if fenced code blocks warrant a lightweight Markdown parser like `swift-markdown`.

### Change Log
- **v1.1 (2026-12-08):** Added always-present Event Streams status indicator button in `WorkspaceToolbar`, `EventStreamsPopover` listing active PR streams (click opens on GitHub), off-main `EventStreamsSnapshot` formatting in `DisplaySnapshotBuilder+EventStreams`, and General Settings toggle.
- **v1 (2026-12-06):** Initial living specification for UI engineering architecture: strict zero-non-rendering-work `@MainActor` isolation with off-main `DisplaySnapshotBuilder`, exhaustive `AsyncState` (`initial`, `loading`, `success`, `failure`) & `ActionState` primitives, clean modern macOS design system, snappy interruptible `Motion` tokens, tasteful "Right Meow" flourishes with Reduce Motion compliance, and performance/testing verification rules.
