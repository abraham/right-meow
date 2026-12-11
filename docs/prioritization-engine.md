# Prioritization Engine — Living Specification

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** `Domain` (deterministic core) & `AI` (fast-follow refinement adapters)
> **Related:** [architecture.md](./architecture.md) · [design.md](./design.md) · [ui.md](./ui.md) · [ai.md](./ai.md)

---

## 1. Purpose & Design Goals

Right Meow exists to answer one question accurately and quickly: **"What is the single best GitHub task I should act on next?"**

### Goals
1. **Actionability over noise:** Surface tasks where the authenticated user is the immediate bottleneck (unblocking a teammate, fixing a broken PR, responding to a waiting Copilot session) ahead of passive awareness.
2. **Explainability by construction:** Every score is composed of named, typed `ScoreComponent`s and distilled into concise `RankingReason` badges shown directly in the Focus Card UI.
3. **Deterministic, pure core:** Rule-based ranking lives in `Domain` with zero networking, persistence, or UI dependencies. Given the same inputs (`candidates`, `RankingContext`, `RankingPolicy`), it always produces the exact same ordered list in `< 5 ms`.
4. **Graceful degradation:** Partial API failures, rate limits, SSO restrictions, or unavailable AI providers never break ranking; missing signals are represented explicitly as `.unknown` rather than treated as false positives.
5. **Anti-thrash stability:** Background refreshes and async AI refinements must not yank an active task out from under the user while they are reading or composing an action.
6. **Composable hybrid AI:** Fast-follow AI providers (**Apple Foundation Models** for simple on-device tasks; **Copilot SDK** for complex multi-context reasoning) refine a bounded top-K window behind a strict protocol without violating hard eligibility or scope invariants.

### Non-Goals (v1)
- Cross-workspace global ranking (ranking is always scoped to the active header selection: `Personal` or a single `Organization`).
- Black-box ML ranking without human-readable reasons.
- Fetching full git diffs or complete comment histories for every queued item during initial ranking (deep context is lazy-loaded or scoped to top-K).

---

## 2. Pipeline Architecture

Every refresh flows through a clean, testable 7-stage pipeline:

```text
  GitHub Sources (Issues, Authored/Assigned PRs, Reviews, Mentions, Notifications, Copilot Tasks)
         │
         ▼
  [1. Normalize]       Map REST/GraphQL DTOs → canonical TaskItem candidates (in GitHubAPI)
         │
         ▼
  [2. Deduplicate]     Merge items referring to the same GitHub entity; union TaskSources
         │
         ▼
  [3. Scope & Filter]  Enforce Personal/Org boundary, drop ineligible, snoozed, & skipped items
         │
         ▼
  [4. Extract Signals] Evaluate typed signals (PR health, review state, Copilot state, recency)
         │
         ▼
  [5. Rule Score]      Compute deterministic base score + modifiers + aging + tie-breakers
         │
         ▼
  [6. AI Refine*]      Optional fast-follow pass over top-K (Apple Foundation Models / Copilot SDK)
         │
         ▼
  [7. Explain & Pin]   Select top 1–3 UI RankingReasons + apply focus-stability hysteresis
         │
         ▼
  Ordered [RankedTask] → UI renders #1 Focus Card + "Next up" preview
```

\* *Stage 6 is a no-op in v1 (`RulesOnlyReranker`) and runs asynchronously after Stage 5 so deterministic results render immediately.*

---

## 3. Domain Contracts

All prioritization logic operates on pure value types in `Domain`:

```swift
package enum WorkspaceScope: Hashable, Sendable {
    /// Only repositories where owner.login == currentUser.login (case-insensitive)
    case personal(ownerLogin: String)
    /// Only repositories owned by the selected GitHub organization
    case organization(login: String)
}

package enum TaskKind: Hashable, Sendable {
    case pullRequest
    case issue
    case copilotSession
    case notificationOnly // e.g., Discussions, Releases, or unresolvable subjects
}

package enum TaskSource: Hashable, Sendable {
    case assignedIssue
    case authoredPR
    case assignedPR
    case reviewRequestedDirectly
    case reviewRequestedViaTeam(teamSlug: String)
    case directMention
    case unreadNotification(reason: NotificationReason)
    case copilotAgentTask(taskID: String)
    case ownedRepository
}

package enum SignalAvailability<Value: Equatable & Sendable>: Equatable, Sendable {
    case known(Value)
    case unknown(reason: String) // e.g., rate-limited, SSO-blocked, not yet enriched
}

package struct PRHealth: Equatable, Sendable {
    package let isDraft: Bool
    package let mergeableState: SignalAvailability<MergeableState> // .clean, .conflicting, .behind, .blocked
    package let checksState: SignalAvailability<ChecksRollup>      // .passing, .failing(count:), .pending
    package let reviewDecision: SignalAvailability<ReviewDecision> // .approved, .changesRequested, .reviewRequired
    package let hasUnresolvedReviewThreads: SignalAvailability<Bool>
    package let additions: Int?
    package let deletions: Int?
}

package enum CopilotSessionState: String, Equatable, Sendable {
    case queued
    case inProgress = "in_progress"
    case waitingForUser = "waiting_for_user"
    case completed
    case failed
    case idle
    case timedOut = "timed_out"
    case cancelled
}

package struct IssueMetadata: Equatable, Sendable {
    package let labels: [String]
    package let issueType: String?
    package let ancestorIssueIDs: [TaskCanonicalID] // immediate parent → root
    package var isEpic: Bool { ... }              // label "epic" or issueType "epic" (case-insensitive)
}

package struct TaskItem: Identifiable, Equatable, Sendable {
    package let canonicalID: TaskCanonicalID // e.g. repoFullName + kind + number, or copilotTaskID
    package let repoOwner: String
    package let repoName: String
    package let kind: TaskKind
    package let number: Int?
    package let title: String
    package let url: URL
    package let authorLogin: String
    package let isAuthorBot: Bool
    package let sources: Set<TaskSource>
    package let isOpen: Bool
    package let updatedAt: Date
    package let lastHumanActivityAt: Date?
    package let lastActivityByCurrentUser: Bool
    package let prHealth: PRHealth?
    package let issueMetadata: IssueMetadata?
    package let copilotState: CopilotSessionState?
    package let linkedPRNumber: Int?
    package let notificationThreadID: String?
    package let snoozeExpiredAt: Date? // optional explicit override; production passes expired snoozes via RankingContext
}
```

### Engine Output & Protocols

```swift
package struct ScoreComponent: Equatable, Sendable {
    package let signalID: RankingSignalID // typed stable identifier, e.g. .prAuthoredMergeConflict
    package let delta: Double             // signed point contribution
    package let explanation: String       // concise human-readable label for inspector/UI
    package let category: SignalCategory
}

package struct RankingReason: Equatable, Sendable {
    package let badgeText: String         // e.g. "Merge conflict", "Copilot waiting for you"
    package let severity: Severity        // .critical, .high, .normal, .info
    package let signalID: RankingSignalID
}

package struct RankedTask: Identifiable, Equatable, Sendable {
    package var id: TaskCanonicalID { item.canonicalID }
    package let item: TaskItem
    package let primarySignalID: RankingSignalID?
    package let deterministicScore: Double
    package let finalScore: Double
    package let components: [ScoreComponent]
    package let reasons: [RankingReason] // top 1–3 reasons ordered by impact
    package let aiAnnotation: AIAnnotation?
}

package protocol TaskPrioritizing: Sendable {
    func rank(
        items: [TaskItem],
        context: RankingContext,
        policy: RankingPolicy
    ) -> [RankedTask]
}

/// Feature adapter sitting in AppCore that constructs a typed `AIInferenceRequest<[AIRefinement]>`
/// (with closed-world candidate ID allowlist & delta clamping) and executes it via `AIPipelineExecuting`
/// defined in `ai.md`.
package protocol TaskAIRefining: Sendable {
    func refine(
        topCandidates: [RankedTask],
        tier: AICapabilityTier,
        context: RankingContext
    ) async -> AIExecutionOutcome<[AIRefinement]>
}
```

---

## 4. Deduplication & Merging Rules (Stage 2)

A single unit of work frequently arrives from multiple endpoints (e.g., an authored PR also triggers an unread notification, a direct `@mention`, and a linked Copilot cloud agent session).

### Canonical Key Rules
1. **Issues & Pull Requests:** Keyed by `(repoOwner.lowercased(), repoName.lowercased(), number)`.
   - Note: GitHub shares numbering between issues and PRs within a repo, so if one source reports an item as a notification referencing `/issues/418` and another reports PR `#418`, they share the same canonical key and resolve to `kind = .pullRequest`.
2. **Copilot Cloud Agent Tasks:**
   - If the task has a `linkedPRNumber`, merge it into the PR's canonical key `(owner, repo, linkedPRNumber)` so the user sees **one** unified Focus Card containing both the Copilot session status (`waiting_for_user` / `completed` / `failed`) and the linked PR's CI/mergeability state.
   - If the task has no linked PR yet (e.g., `failed` before opening a PR, or `waiting_for_user` during planning), key it by `copilotTaskID` with `kind = .copilotSession`.
3. **Standalone Notifications:** Keyed by `notificationThreadID` only when no issue/PR number can be resolved.

### Field Merge Precedence
- `sources`: Set union of all contributing sources.
- `updatedAt` / `lastHumanActivityAt`: Maximum (most recent) timestamp.
- `prHealth`: Prefer enriched GraphQL/PR-endpoint `.known` values over `.unknown`.
- `copilotState`: Retain the most recent session state; if multiple sessions target the same PR, prefer active/actionable states (`waiting_for_user` > `failed` > `completed` > `in_progress`).
- `notificationThreadID`: Preserve so "Mark Done" (and automatic mark-done when handling a task) works directly from the unified card.

---

## 5. Workspace Scope & Eligibility Filtering (Stage 3)

Before scoring, candidates must pass hard invariants:

1. **Workspace Scope Invariant:**
   - `.personal(ownerLogin)`: Keep **only** items where `item.repoOwner.caseInsensitiveCompare(ownerLogin) == .orderedSame`.
   - `.organization(login)`: Keep **only** items where `item.repoOwner.caseInsensitiveCompare(login) == .orderedSame`.
2. **Local Deferrals (`Storage`):**
   - Exclude items with an active snooze (`snoozedUntil > context.now`).
   - Exclude items skipped in the current session (`skippedIDs.contains(item.canonicalID)`).
   - *Recently woken snoozes:* If `snoozedUntil <= context.now` and within the 2-hour wake window (`RankingContext.defaultSnoozeWakeWindow`), `WorkspaceCoordinator` passes expiration timestamps via `RankingContext.recentlyExpiredSnoozeDates` so the item receives a trust-preserving `mod.snooze_woke` wake bump.
3. **Actionability Gate (Drop Non-Actionable Items):**
   - Drop closed/merged issues and PRs **unless** they have an unread notification explicitly requiring attention (e.g., failed post-merge CI or unread direct `@mention`). When a closed item *is* surfaced via an unread notification, the Focus Card exposes `[ Reopen Issue ]` / `[ Reopen PR ]`; additionally, closing an open item triggers a brief Undo/Reopen toast ([design.md](./design.md) Screen 10) so accidental closes can be reversed immediately.
   - Drop Copilot cloud agent sessions in `.queued`, `.inProgress`, or `.cancelled` states (unless the linked PR itself has an independent user blocker, in which case the PR remains eligible without a Copilot-action signal).
   - Drop authored PRs that are `isDraft == true` with passing/pending checks and no mentions/review comments, *unless* the user has no higher-priority work (handled as a heavy dampener rather than hard drop so draft PRs can still appear if nothing else is queued).

---

## 6. Deterministic Scoring Model (Stage 5)

The score uses a **max-primary + bounded-additive** structure rather than unbounded summation. This prevents 5 minor low-value signals from beating 1 true critical blocker.

```text
score = primarySignalScore
      + min(secondarySignalsSum, secondaryCap)   // secondaryCap = 35
      + modifiersSum                             // draft/bot dampeners, convergence, wake bump
      + timeAdjustment                           // recency boost + anti-starvation aging
```

### 6.1 Primary & Secondary Signal Weights (v1 Baseline)

| Signal ID | Condition | Weight | Category | UI Badge Example |
| :--- | :--- | ---: | :--- | :--- |
| `copilot.waiting_for_user` | Copilot session state is `waiting_for_user` | **+95** | Copilot | `Copilot waiting for you` |
| `pr.authored.merge_conflict` | Authored/assigned open PR has `.conflicting` merge state | **+90** | PR Blocker | `Merge conflict` |
| `pr.workflows_awaiting_approval` | Open PR has GitHub Actions workflow runs awaiting maintainer approval (`conclusion == ACTION_REQUIRED`) and viewer has write access | **+88** | PR Blocker | `1 workflow awaiting approval` |
| `pr.authored.ci_failing` | Authored/assigned open PR has `.failing` checks | **+85** | PR Blocker | `2 checks failing` |
| `pr.authored.changes_requested` | Authored/assigned open PR has `.changesRequested` | **+80** | PR Blocker | `Changes requested` |
| `pr.review_requested.direct` | User directly requested as reviewer on open non-draft PR | **+75** | Review | `Review requested` |
| `pr.authored.unresolved_threads` | Authored/assigned open PR has unresolved review comments (`hasUnresolvedReviewThreads == .known(true)`) without `.changesRequested` | **+72** | PR Blocker | `Unresolved comments` |
| `copilot.completed_review` | Copilot session `completed` (unreviewed/unread) | **+70** | Copilot | `Copilot ready for review` |
| `copilot.failed` | Copilot session `failed` or `timed_out` | **+68** | Copilot | `Copilot task failed` |
| `mention.direct` | Direct `@mention` of user (human author, not self) | **+65** | Mention | `Direct mention` |
| `pr.authored.ready_to_merge` | Authored PR `.approved`, `.clean`, checks `.passing`, non-draft | **+62** | PR Ship | `Ready to merge` |
| `pr.draft.ready_for_review` | Open draft PR (authored/assigned, Copilot not in-progress, or owned repo) with checks `.passing` and no conflict, change request, or pending workflow approval | **+58** | PR Ship | `Draft CI passing` |
| `issue.assigned` | Open issue assigned to user | **+50** | Assigned | `Assigned to you` |
| `pr.review_requested.team` | Review requested only via a team membership | **+45** | Review | `Team review requested` |
| `pr.assigned.open` | Open PR assigned to user (no active blockers) | **+42** | Assigned | `Assigned PR` |
| `repo.open_pr` | Open PR in an owned Personal repository (when not already covered by authored/assigned/review signals) | **+40** | Repository | `Open PR` |
| `notif.unread.author_or_comment` | Unread notification (`author`, `comment`, `ci_activity`) | **+35** | Notification | `Unread activity` |
| `repo.open_issue` | Open unassigned issue in an owned Personal repository | **+30** | Repository | `Open issue` |
| `pr.authored.open` | Open non-draft authored PR waiting on review with no active blockers | **+25** | PR Ship | `Authored PR` |
| `notif.unread.subscribed` | Unread passive notification (`subscribed`, `state_change`) | **+15** | Notification | `Subscribed update` |

*How primary + secondary works:*
The highest-weight matching signal supplies `primarySignalScore`. All other matching signals are scaled by `0.35` and summed up to `secondaryCap = 35`. When `rawSecondary > 35`, a negative `system.secondary_cap` component is appended so `sum(components.delta) == deterministicScore` always holds.
Each signal, modifier, and time adjustment can also be scaled by a per-signal user multiplier in `RankingPolicy.signalMultipliers` (`0.1×`–`2.0×`, default `1.0×`), configurable from Settings › **Signals**.
Example: An authored PR with a merge conflict (`90`) + failing checks (`85 * 0.35 = 29.75`) + direct mention (`65 * 0.35 = 22.75`) yields `90 + min(52.5, 35) = 125`—clearly ahead of a single-signal conflict (`90`) without allowing low-priority noise to overtake a critical blocker.

### 6.2 Modifiers & Dampeners

| Modifier ID | Condition | Delta | Rationale |
| :--- | :--- | ---: | :--- |
| `mod.multi_source` | Item appears in ≥ 2 independent actionable sources | **+6** per extra (cap **+12**) | Cross-channel convergence signals real urgency. |
| `mod.snooze_woke` | Item's local snooze expired within last 2 hours | **+15** | Ensures user-scheduled follow-ups actually resurface. |
| `mod.small_pr_quick_win` | Review requested & `(additions + deletions) <= 150` | **+8** | Fast unblocking wins keep team velocity high. |
| `mod.epic_sub_issue` | Open issue in queue is a direct or nested sub-issue of an open epic (`label: "epic"` or `issueType: "epic"`, case-insensitive) assigned to the user in the active workspace | **+10** | Advances work under epics the user owns (still applies if the epic itself is snoozed/skipped; surfaces an `Epic sub-issue` reason badge). |
| `mod.security_or_bounty` | A Projects (v2) Status column or label contains the whole word `security` or `bounty` (case-insensitive, split on non-alphanumerics, so `security`, `area: security`, `🔒 Security`, `bug-bounty`, and `Bounty` match while `insecurity` and `bountiful` don't). Applied once even if both appear. | **+25** | Security issues and bounty work carry elevated urgency and risk; surfaces a `Security`, `Bounty`, or `Security & bounty` reason badge. |
| `mod.draft_pr` | `prHealth.isDraft == true` and not awaiting workflow approval or passing CI ready for review | **-35** | Drafts rarely block teammates (skipped when CI workflows are stalled awaiting approval or CI is passing so the draft can be marked ready for review). |
| `mod.bot_author` | `isAuthorBot == true` and not Copilot cloud agent or awaiting workflow approval | **-20** | Human teammates take precedence over automated dependency bumps, without penalizing bot PRs stalled on CI approval. |
| `mod.self_last_actor` | `lastActivityByCurrentUser == true` and no failing CI/conflict/review | **-25** | Waiting on someone else's reply, not the user. |
| `mod.review_ci_failing` | Review requested on someone else's PR whose CI is failing | **-15** | Avoid reviewing broken PRs before the author fixes CI (unless directly mentioned). |
| `mod.parked` | A Projects (v2) Status column or label marks the issue/PR as parked: `backlog`, `icebox`, `someday`, `later`, `on hold`. Values are split on `:` and `/`; a segment matches when its letters and digits equal a term (so `status: Backlog`, `🧊 Icebox`, and `On-Hold` match, `backlog-cleanup` doesn't). | **-30** | Kanban "not now" columns signal the team has deliberately deferred the work; urgent signals (Copilot waiting, blockers, review requests) still outrank it. |
| `mod.blocked` | The issue has open "blocked by" issues (`issueDependenciesSummary.blockedBy > 0`; closed blockers don't count), or a label or Projects (v2) Status column matches `blocked` using the same segment rules as `mod.parked` (`status: Blocked` and `⛔ Blocked` match, `unblocked` doesn't). Stacks with `mod.parked`. | **-30** | The user can't make progress until something else lands, so the queue surfaces actionable work first. |

### 6.3 Time Dynamics (Recency + Anti-Starvation)

Time adjustment is bounded to `[-15, +18]` so recency breaks ties and rewards responsiveness without overriding urgency tiers:

1. **Freshness Boost (0 to +15):**
   - Activity within last 1 hour: `+15`
   - 1–6 hours: `+10`
   - 6–24 hours: `+5`
   - 1–3 days: `+2`
2. **Aging / Anti-Starvation (for actionable blockers, reviews, & assigned items):**
   - Review requests waiting > 48 hours without review: `+3` per day overdue (capped at `+12`) so teammates aren't left hanging indefinitely.
   - Assigned issues untouched > 14 days: gentle decay (`-5`) unless directly mentioned, preventing stale backlog items from crowding out active work.
3. **Passive Notification Decay:**
   - Unread `subscribed` notifications older than 3 days decay linearly down to `-15`.

### 6.4 Deterministic Tie-Breaking

Scores are compared after rounding to the nearest `0.001`, so tasks whose `finalScore`s round to the same value tie. Rounding (rather than treating any two scores within `0.001` as equal) keeps ties transitive, so the order never depends on input order. Ties fall through, in order, to:
1. Higher `primarySignalScore` (true blocker beats accumulated minor signals).
2. Higher `deterministicScore` (when an AI refinement moved `finalScore`).
3. Human-authored activity before bot-authored activity.
4. More recent `lastHumanActivityAt ?? updatedAt`.
5. Smaller PR diff size (when both tasks have known diff stats).
6. Stable lexicographical order on `canonicalID` (guarantees zero jitter across refreshes).

---

## 7. Focus Stability & Anti-Thrash Rules (Stage 7)

Rapid background refreshes should feel crisp, never disorienting:

1. **Active Action Lock:** While the user has an open inline composer, confirmation sheet, or in-flight action (`actionState != .idle`) on the currently focused task, **pin the current task as #1** until the action completes or is cancelled. Queue updates apply cleanly beneath it.
2. **Switch Hysteresis (Passive Background Refresh):** During automatic background polling (not an explicit manual `[↻]` refresh or post-action advance), only replace the currently displayed #1 task if a new contender beats it by at least **`+12` points** *or* belongs to a higher critical tier (e.g., a new `waiting_for_user` Copilot session or CI failure arrives).
3. **Immediate Advance on User Action:** Completing a consequential action (Approve, Request Changes, Close, Mark Done on notification-only, Snooze, Skip, Assign to Copilot) immediately transitions to the next ranked task using the snappy directional spring animation (`Motion.cardSwap`) defined in [ui.md](./ui.md) and [design.md](./design.md).

---

## 8. Fast-Follow AI Tiering Specification (Stage 6)

AI prioritization is strictly **additive and optional**, executed through the hardened `AIPipelineExecuting` runtime defined in [ai.md](./ai.md) (which handles consent/org privacy policy, outbound secret scrubbing, untrusted-data framing, SHA-256 memoization, timeouts, and circuit breaking). Deterministic ranking always executes first and renders immediately.

### Ranking-Specific Guardrails (Passed as `AIInferenceRequest.validateOutput`)
- AI **cannot** invent tasks, bypass `WorkspaceScope`, or resurrect filtered/snoozed/skipped items (closed-world ID allowlist validation rejects unknown IDs).
- AI receives only a bounded **top-K** candidate list (`K = 8` for `.onDeviceSimple`; `K = 20` for `.remoteComplex`).
- Every AI score adjustment is **clamped** (`±15` pts for `.onDeviceSimple`; `±25` pts for `.remoteComplex`) and must emit a structured `ScoreComponent` + short rationale so the UI can explain *why* AI adjusted the order.
- Any `.unavailable`, `.rejected`, or `.failed` `AIExecutionOutcome` retains deterministic order cleanly.

### Tier 1 — Apple Foundation Models (On-Device, Simple Tasks)
- **Latency budget:** `<= 400 ms`, zero network calls, zero token cost.
- **Responsibilities:**
  - **Semantic urgency hint:** Inspect the latest comment/body snippet of top-8 items for explicit human urgency cues (e.g., *"blocking prod deploy"*, *"take your time / low priority"*, *"question for @user"*).
  - **Close-score tie-breaking:** Break ties between top candidates within a `10`-point deterministic gap.
  - **Explanation polish:** Optionally tighten `RankingReason` / context summary into a crisp one-liner for the Focus Card.
- **Availability:** Gracefully disabled on unsupported macOS versions/hardware; never blocks startup.

### Tier 2 — Copilot SDK (Complex Multi-Context Reasoning)
- **Latency budget:** Asynchronous background pass (`<= 4 s` timeout), explicit user opt-in in Settings, logged in the Activity Log sidebar.
- **Responsibilities:**
  - **Cross-task dependency reasoning:** Identify when PR A unblocks PR B or Issue C in the same org/repo.
  - **Effort vs. leverage prioritization:** Weigh complex multi-file reviews vs. quick high-impact unblockers.
  - **Copilot delegation suggestions:** Flag well-scoped assigned issues as good candidates for the `"✦ Assign to Copilot"` in-app action.
- **UX Integration:** Because Tier 2 takes longer than instant render, it runs asynchronously; if it promotes a different task while the user is idle on the card, offer a non-disruptive subtle pill (`"✦ Copilot suggests #412 next · [Switch]"`) rather than unexpectedly jumping the screen.

---

## 9. User Policy & Presets (`RankingPolicy`)

Exposed in Settings (`⌘,`) so users can steer ranking without writing raw weights:

- **Presets:**
  - **Balanced (Default):** Uses the baseline table in §6.1.
  - **Unblock Team:** Boosts direct & team review requests (`+15`) and direct mentions (`+10`).
  - **Ship My PRs:** Boosts authored PR blockers, ready-to-merge PRs (`+15`), and Copilot sessions (`+10`).
  - **Inbox Triage:** Boosts unread notifications (`+15`) and assigned issues (`+10`).
- **Boolean Toggles (from [design.md](./design.md)):**
  - Prioritize PR merge conflicts & failing CI checks (default `on`).
  - Prioritize Copilot sessions waiting for user / ready to review (default `on`).
  - Boost direct `@mentions` and review requests (default `on`).
  - Include draft PRs in queue (default `on`, damped).

---

## 10. Verification, Evaluation & Tuning

Because the engine is pure in `Domain`, every rule and edge case is verified with fast deterministic tests (`swift test`):

### Required Golden Test Matrix
1. **Priority ordering invariants:**
   - Copilot `waiting_for_user` > authored PR merge conflict > failing CI > changes requested > direct review request > assigned issue > passive notification.
   - Direct review request > team-only review request.
   - Human comment mention > bot-authored Dependabot PR.
   - Authored PR ready-to-merge beats stale assigned backlog issue.
2. **Deduplication & provenance:**
   - Same PR arriving from Authored PR + Notification + Mention + Copilot session merges into 1 `TaskItem` with all 4 sources and unified reasons.
   - Copilot session without a PR stays standalone; once linked to a PR, merges cleanly.
3. **Scope & deferral invariants:**
   - `Personal` excludes org repos even when the user is assigned or mentioned there.
   - Active snooze hides item; expired snooze restores item with wake bump.
   - Session skip hides item without mutating GitHub state.
4. **Partial data resilience:**
   - `.unknown` CI checks or `.unknown` mergeability never trigger `ci_failing` or `merge_conflict` signals.
   - Missing Copilot source (e.g., 403/SSO error) still ranks remaining items accurately.
5. **Stability & tie-breaking:**
   - Identical inputs across 100 runs produce byte-identical ordering.
   - Passive refresh within `+12` hysteresis does not swap the focused card.
   - Active composer lock prevents card swap mid-edit.
6. **AI guardrail tests (fast-follow):**
   - Mock AI provider returning out-of-range deltas is clamped; returning unknown/snoozed IDs is rejected; timeout falls back to deterministic order.

### Ongoing Tuning Loop (Living Spec Discipline)
- Track **local-only** diagnostics in `Storage` (never sent externally): when users consistently **Skip** or **Snooze** the #1 task for a given `signalID`, surface a summary in a future debug view so baseline weights in §6 can be iteratively tuned based on real usage.

---

## 11. Open Questions & Change Log

### Open Questions to Revisit After Dogfooding
- Should urgent activity (e.g., new direct `@mention` or CI failure) optionally **wake a snoozed task early**, or should snoozes always be strictly respected until expiration? *(v1 default: strictly respect snooze.)*
- Should `Personal` ever offer an optional toggle for "Assigned to me across all repos" (e.g., OSS contributions outside owned orgs), or stay strictly owned-by-user? *(v1 decision: strictly repos owned by authenticated user.)*
- What exact `K` and prompt budget gives the best signal-to-noise ratio for Apple Foundation Models on Apple Silicon Macs?

### Change Log
- **v1.1 (2026-12-06):** Aligned Stage 6 AI refinement contracts (`TaskAIRefining` / `AICapabilityTier` / `AIExecutionOutcome`) with [ai.md](./ai.md)'s `AIPipelineExecuting` pipeline and clarified Reopen entry points for closed items.
- **v1 (2026-12-06):** Initial living specification covering the 7-stage pipeline, Swift `Domain` contracts, max-primary + bounded-additive deterministic scoring model, Copilot cloud agent & PR blocker signals, anti-thrash stability rules, and tiered fast-follow AI guardrails (Apple Foundation Models + Copilot SDK).
