# Prioritization Engine — Living Specification

> **Status:** Living Spec · v1.2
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

Every refresh flows through a 7-stage pipeline. `RuleBasedPrioritizer.rank` runs Stages 2–5; `WorkspaceCoordinator` runs Stage 7.

```text
  GitHub Sources (Issues, Authored/Assigned PRs, Reviews, Mentions, Notifications, Copilot Tasks)
         │
         ▼
  [1. Normalize]       Map REST/GraphQL DTOs → canonical TaskItem candidates (GitHubAPI mappers)
         │
         ▼
  [2. Deduplicate]     Merge items referring to the same GitHub entity; union TaskSources
         │
         ▼
  [3. Scope & Filter]  Enforce Personal/Org boundary, drop ineligible, snoozed, & skipped items
         │
         ▼
  [4. Facts & Rules]   Derive TaskFacts once per item; run the declarative RankingRule registry
         │
         ▼
  [5. Score & Explain] Max-primary + bounded secondary + modifiers + time dynamics; pick reasons & urgency
         │
         ▼
  [6. AI Refine*]      Optional fast-follow pass over top-K (Apple Foundation Models / Copilot SDK)
         │
         ▼
  [7. Pin]             FocusStabilizer: action lock + passive-refresh hysteresis
         │
         ▼
  Ordered [RankedTask] → UI renders #1 Focus Card + "Next up" preview
```

- Storage already deduplicates on write; Stage 2 runs again inside `rank` as a safety net for callers that pass raw source items.
- `TaskFacts` are derived before Stage 3 so the eligibility gate, every rule, and time dynamics read the same answers. The epic index is built from all deduplicated items before filtering, so snoozing or skipping an epic still boosts its sub-issues.

\* *Stage 6 is implemented (`PipelineTaskAIRefiner` + `TaskAIRefinementGuardrails`) but not yet invoked by `WorkspaceCoordinator`, so production order is deterministic. When it's wired in, it must run before Stage 7 so pinning and hysteresis still hold.*

---

## 3. Domain Contracts

All prioritization logic operates on pure value types in `Domain` (abridged; see `Sources/Domain/Tasks/TaskModels.swift` and `Sources/Domain/Ranking/`):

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
    package let workflowsAwaitingApprovalCount: Int // ACTION_REQUIRED runs the viewer can approve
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
    case unknown
}

package struct IssueMetadata: Equatable, Sendable {
    package let labels: [String]
    package let issueType: String?
    package let ancestorIssueIDs: [TaskCanonicalID] // immediate parent → root
    package let openBlockerCount: Int               // open "blocked by" issues
    package var isEpic: Bool { ... }                // label "epic" or issueType "epic" (case-insensitive)
}

/// Labels and GitHub Projects (v2) Status column values shared by issues and PRs.
package struct WorkflowMetadata: Equatable, Sendable {
    package let labels: [String]
    package let projectStatuses: [String] // empty when the token can't read projects
}

package struct TaskItem: Identifiable, Equatable, Sendable {
    package let canonicalID: TaskCanonicalID // e.g. "pr:owner/repo#418", "issue:owner/repo#12", "notif:<thread>"
    package let repoOwner: String
    package let repoName: String
    package let kind: TaskKind
    package let number: Int?
    package let title: String
    package let url: URL
    package let authorLogin: String
    package let authorAvatarURL: URL?
    package let isAuthorBot: Bool
    package let sources: Set<TaskSource>
    package let isOpen: Bool
    package let updatedAt: Date
    package let lastHumanActivityAt: Date?
    package let lastActivityByCurrentUser: Bool
    package let prHealth: PRHealth?
    package let issueMetadata: IssueMetadata?
    package let workflow: WorkflowMetadata?
    package let copilotState: CopilotSessionState?
    package let linkedPRNumber: Int?
    package let notificationThreadID: String?
    package let snoozeExpiredAt: Date? // optional explicit override; production passes expired snoozes via RankingContext
}
```

### Engine Inputs, Output & Protocols

```swift
package struct RankingContext: Equatable, Sendable {
    package let currentUserLogin: String
    package let scope: WorkspaceScope
    package let now: Date
    package let snoozedIDs: Set<TaskCanonicalID>
    package let skippedIDs: Set<TaskCanonicalID>
    package let recentlyExpiredSnoozeDates: [TaskCanonicalID: Date] // woke within RankingTuning.snoozeWakeWindow
}

package struct ScoreComponent: Equatable, Sendable {
    package let signalID: RankingSignalID // typed stable identifier, e.g. .prAuthoredMergeConflict
    package let delta: Double             // signed point contribution
    package let explanation: String       // concise human-readable label for the score breakdown
    package let category: SignalCategory  // from the signal's definition
    package let badgeText: String?        // reason badge it can surface; nil for score-only adjustments
}

package struct RankingReason: Equatable, Sendable {
    package let badgeText: String         // e.g. "Merge conflict", "Copilot waiting for you"
    package let severity: ReasonSeverity  // .critical, .high, .normal, .info (from the signal's definition)
    package let signalID: RankingSignalID
}

package struct RankedTask: Identifiable, Equatable, Sendable {
    package var id: TaskCanonicalID { item.canonicalID }
    package let item: TaskItem
    package let primarySignalID: RankingSignalID?
    package let deterministicScore: Double
    package let finalScore: Double
    package let components: [ScoreComponent]
    package let reasons: [RankingReason] // top 1–3 reasons ordered by impact (§6.5)
    package let aiAnnotation: AIAnnotation?
    package var primarySignalScore: Double { ... }
    package var urgency: FocusUrgencyTier { ... } // across every matched component (§6.5)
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

### Signal Catalog, Rules & Tuning

- **`RankingSignalDefinition`** (one per configurable `RankingSignalID`, in `RankingSignalID+Definitions.swift`): Settings title and detail, base `weight` (`.fixed` or `.range`), Settings `group`, score `category`, badge `severity`, `presetBoosts`, and an optional Settings `toggle`. It's the single source of truth for everything in §6.1, §6.2, and §9 except match conditions.
- **`RankingRule`** (internal): one per signal or modifier. Holds the `RankingSignalID`, the rules that suppress it (`suppressedBy`), and a match closure over `TaskFacts` and the pass's environment (`RankingContext` + `RankingTuning`) that returns the badge, explanation, and, for size-varying modifiers, a delta.
- **`RankingTuning`**: every numeric threshold, cap, and window in this spec (secondary scale and cap, modifier thresholds, time dynamics, hysteresis, AI limits). `RuleBasedPrioritizer`, `FocusStabilizer`, and the AI guardrails take it as a parameter that defaults to `.default`.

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

Before scoring, candidates must pass hard invariants (`RuleBasedPrioritizer+Eligibility.swift`):

1. **Workspace Scope Invariant:**
   - `.personal(ownerLogin)`: Keep **only** items where `item.repoOwner.caseInsensitiveCompare(ownerLogin) == .orderedSame`.
   - `.organization(login)`: Keep **only** items where `item.repoOwner.caseInsensitiveCompare(login) == .orderedSame`.
2. **Local Deferrals (`Storage`):**
   - Exclude items with an active snooze (`context.snoozedIDs`).
   - Exclude items skipped in the current session (`context.skippedIDs`).
   - *Recently woken snoozes:* If `snoozedUntil <= context.now` and within the 2-hour wake window (`RankingTuning.snoozeWakeWindow`), `WorkspaceCoordinator` passes expiration timestamps via `RankingContext.recentlyExpiredSnoozeDates` so the item receives a trust-preserving `mod.snooze_woke` wake bump.
3. **Actionability Gate (Drop Non-Actionable Items):**
   - Drop closed/merged issues and PRs **unless** they carry a notification thread (`notificationThreadID != nil`), i.e. an unread notification surfaced them (e.g., failed post-merge CI or an unread direct `@mention`). When a closed item *is* surfaced, the Focus Card exposes `[ Reopen Issue ]` / `[ Reopen PR ]`; additionally, closing an open item triggers a brief Undo/Reopen toast ([design.md](./design.md) Screen 10) so accidental closes can be reversed immediately.
   - Drop standalone Copilot sessions (`kind == .copilotSession`) in `.queued`, `.inProgress`, or `.cancelled` states. A session merged into its PR keeps the PR eligible; only `waiting_for_user`, `completed`, `failed`, and `timed_out` produce Copilot signals.
   - When **Include draft PRs** is off (`RankingPolicy.includeDraftPRs == false`), drop draft PRs with no direct mention and no blocker in their PR health (workflows awaiting approval, conflict, failing checks, changes requested, or unresolved threads, whoever authored the PR). With it on (the default), drafts stay in the queue and are damped by `mod.draft_pr`.

---

## 6. Deterministic Scoring Model (Stages 4–5)

The score uses a **max-primary + bounded-additive** structure rather than unbounded summation. This prevents 5 minor low-value signals from beating 1 true critical blocker.

```text
score = primarySignalWeight
      + min(Σ secondarySignalWeight × secondaryScale, secondaryCap)   // 0.35, 35
      + Σ modifierDelta                                               // draft/bot dampeners, convergence, wake bump
      + timeAdjustment                                                // recency boost + anti-starvation aging
```

Each rule in the registry (`RankingRule+Signals.swift`, then `RankingRule+Modifiers.swift`) runs in order and is skipped when a rule in its `suppressedBy` set already matched (§6.1.1). Matched signals are sorted by resolved weight (then ID); the first is the primary signal. Weights are resolved through the user's policy (§9). All constants live in `RankingTuning`.

### 6.1 Primary & Secondary Signal Weights

"The user's PR" means an open PR with an `authoredPR` or `assignedPR` source, or whose author is the current user (case-insensitive).

| Signal ID | Condition | Weight | Severity | Category | UI Badge Example |
| :--- | :--- | ---: | :--- | :--- | :--- |
| `copilot.waiting_for_user` | Copilot session state is `waiting_for_user` | **+95** | `critical` | Copilot | `Copilot waiting for you` |
| `pr.authored.merge_conflict` | The user's PR has a `.conflicting` merge state | **+90** | `critical` | PR Blocker | `Merge conflict` |
| `pr.workflows_awaiting_approval` | Any open PR has GitHub Actions workflow runs awaiting maintainer approval (`conclusion == ACTION_REQUIRED`) that the viewer can approve | **+88** | `critical` | PR Blocker | `1 workflow awaiting approval` |
| `pr.authored.ci_failing` | The user's PR has `.failing` checks | **+85** | `critical` | PR Blocker | `2 checks failing` |
| `pr.authored.changes_requested` | The user's PR has `.changesRequested` | **+80** | `high` | PR Blocker | `Changes requested` |
| `pr.review_requested.direct` | User directly requested as reviewer on an open non-draft PR | **+75** | `high` | Review | `Review requested` |
| `pr.authored.unresolved_threads` | The user's PR has unresolved review threads (`hasUnresolvedReviewThreads == .known(true)`) | **+72** | `high` | PR Blocker | `Unresolved comments` |
| `copilot.completed_review` | Copilot session `completed` | **+70** | `high` | Copilot | `Copilot ready for review` |
| `copilot.failed` | Copilot session `failed` or `timed_out` | **+68** | `high` | Copilot | `Copilot task failed` |
| `mention.direct` | Direct `@mention` source, and the user wasn't the last to act | **+65** | `high` | Mention | `Direct mention` |
| `pr.authored.ready_to_merge` | The user's non-draft PR is `.approved`, `.clean`, checks `.passing`, with no unresolved threads | **+62** | `high` | PR Ship | `Ready to merge` |
| `pr.draft.ready_for_review` | Open draft PR (the user's, Copilot's when not queued/in progress, or in an owned repo) with checks `.passing` and no conflict, change request, unresolved threads, or pending workflow approval | **+58** | `high` | PR Ship | `Draft CI passing` |
| `issue.assigned` | Open issue assigned to user | **+50** | `normal` | Assigned | `Assigned to you` |
| `pr.review_requested.team` | Review requested via a team on an open non-draft PR | **+45** | `normal` | Review | `Team review requested` |
| `pr.assigned.open` | Open PR assigned to user | **+42** | `normal` | Assigned | `Assigned PR` |
| `repo.open_pr` | Open PR in an owned Personal repository with no review request of any kind | **+40** | `normal` | Repository | `Open PR` |
| `notif.unread.author_or_comment` | Unread notification with reason `author`, `comment`, `ci_activity`, `assign`, `mention`, or `review_requested` | **+35** | `normal` | Notification | `Unread activity` |
| `repo.open_issue` | Open issue in an owned Personal repository | **+30** | `normal` | Repository | `Open issue` |
| `pr.authored.open` | Open non-draft PR the user authored, outside owned repositories | **+25** | `info` | PR Ship | `Authored PR` |
| `notif.unread.subscribed` | Any other unread notification (`subscribed`, `state_change`, …) | **+15** | `info` | Notification | `Subscribed update` |

*How primary + secondary works:*
The highest-weight matching signal supplies `primarySignalScore`. All other matching signals are scaled by `secondaryScale` (`0.35`) and summed up to `secondaryCap` (`35`). When the raw secondary sum exceeds the cap, a negative `system.secondary_cap` component is appended so `sum(components.delta) == deterministicScore` always holds.
Example: An authored PR with a merge conflict (`90`) + failing checks (`85 * 0.35 = 29.75`) + direct mention (`65 * 0.35 = 22.75`) yields `90 + min(52.5, 35) = 125`—clearly ahead of a single-signal conflict (`90`) without allowing low-priority noise to overtake a critical blocker.

#### 6.1.1 Declared Suppression

Fallback signals and some dampeners declare which earlier rules switch them off. "Any PR blocker" means every signal whose category is PR Blocker. `RankingRuleRegistryTests` enforces that each suppressor runs before the rule it suppresses.

| Rule | Suppressed by |
| :--- | :--- |
| `pr.authored.unresolved_threads` | `pr.authored.changes_requested` |
| `pr.review_requested.team` | `pr.review_requested.direct` |
| `pr.assigned.open` | Any PR blocker, `pr.draft.ready_for_review` |
| `pr.authored.open` | Any PR blocker, `pr.authored.ready_to_merge`, `pr.assigned.open` |
| `repo.open_pr` | Any PR blocker, `pr.authored.ready_to_merge`, `pr.draft.ready_for_review`, `pr.assigned.open` |
| `repo.open_issue` | `issue.assigned` |
| `notif.unread.subscribed` | `notif.unread.author_or_comment` |
| `mod.draft_pr` | `pr.workflows_awaiting_approval`, `pr.draft.ready_for_review` |
| `mod.bot_author` | `pr.workflows_awaiting_approval` |
| `mod.self_last_actor` | Any PR blocker, any Copilot signal, `pr.authored.ready_to_merge`, `pr.draft.ready_for_review` |

### 6.2 Modifiers & Dampeners

Modifier deltas are scaled only by the user's per-signal multiplier; presets and toggles don't apply. Components appear in the order below.

| Modifier ID | Condition | Delta | Severity | Badge | Rationale |
| :--- | :--- | ---: | :--- | :--- | :--- |
| `mod.multi_source` | Item comes from ≥ 2 independent actionable channels (PR owner, issue owner, review, mention, notification, Copilot; owned-repo membership doesn't count) | **+6** per extra (cap **+12**) | `normal` | — | Cross-channel convergence signals real urgency. |
| `mod.snooze_woke` | Item's local snooze expired within the last 2 hours | **+15** | `normal` | `Snooze expired` | Ensures user-scheduled follow-ups actually resurface. |
| `mod.small_pr_quick_win` | Review requested (direct or team) & `(additions + deletions) <= 150` | **+8** | `normal` | — | Fast unblocking wins keep team velocity high. |
| `mod.epic_sub_issue` | Open issue in queue is a direct or nested sub-issue of an open epic (`label: "epic"` or `issueType: "epic"`, case-insensitive) assigned to the user in the active workspace | **+10** | `normal` | `Epic sub-issue` | Advances work under epics the user owns (still applies if the epic itself is snoozed/skipped). |
| `mod.security_or_bounty` | A Projects (v2) Status column or label (workflow or issue labels) contains the whole word `security` or `bounty` (case-insensitive, split on non-alphanumerics, so `security`, `area: security`, `🔒 Security`, `bug-bounty`, and `Bounty` match while `insecurity` and `bountiful` don't). Applied once even if both appear. | **+25** | `high` | `Security`, `Bounty`, or `Security & bounty` | Security issues and bounty work carry elevated urgency and risk. |
| `mod.draft_pr` | Draft PR (suppressed while workflows await approval or CI passes so it can be marked ready, §6.1.1) | **-35** | `normal` | — | Drafts rarely block teammates. |
| `mod.parked` | A Projects (v2) Status column or label marks the issue/PR as parked: `backlog`, `icebox`, `someday`, `later`, `on hold`. Values are split on `:` and `/`; a segment matches when its letters and digits equal a term (so `status: Backlog`, `🧊 Icebox`, and `On-Hold` match, `backlog-cleanup` doesn't). | **-30** | `info` | `Parked` | Kanban "not now" columns signal the team has deliberately deferred the work; urgent signals (Copilot waiting, blockers, review requests) still outrank it. |
| `mod.blocked` | The issue has open "blocked by" issues (`issueDependenciesSummary.blockedBy > 0`; closed blockers don't count), or a label or Projects (v2) Status column matches `blocked` using the same segment rules as `mod.parked` (`status: Blocked` and `⛔ Blocked` match, `unblocked` doesn't). Stacks with `mod.parked`. | **-30** | `info` | `Blocked` | The user can't make progress until something else lands, so the queue surfaces actionable work first. |
| `mod.bot_author` | `isAuthorBot == true` and the item has no Copilot state (suppressed while workflows await approval) | **-20** | `normal` | — | Human teammates take precedence over automated dependency bumps, without penalizing bot PRs stalled on CI approval. |
| `mod.self_last_actor` | `lastActivityByCurrentUser == true` (suppressed by any PR blocker, Copilot signal, ready-to-merge, or draft-ready signal) | **-25** | `normal` | — | Waiting on someone else's reply, not the user. |
| `mod.review_ci_failing` | Review requested on someone else's PR whose CI is failing, without a direct mention | **-15** | `normal` | — | Avoid reviewing broken PRs before the author fixes CI. |

### 6.3 Time Dynamics (Recency + Anti-Starvation)

Age is measured from `lastHumanActivityAt ?? updatedAt`. The combined adjustment is clamped to `[-15, +18]` and then scaled by the `time.adjustment` multiplier, so recency breaks ties and rewards responsiveness without overriding urgency tiers. It's omitted from `components` when it rounds to zero.

1. **Freshness Boost (0 to +15):**
   - Activity within last 1 hour: `+15`
   - 1–6 hours: `+10`
   - 6–24 hours: `+5`
   - 1–3 days: `+2`
2. **Aging / Anti-Starvation:**
   - Non-draft PRs with a review request waiting > 48 hours: `+3` per day overdue (capped at `+12`) so teammates aren't left hanging indefinitely.
   - Assigned issues untouched > 14 days: gentle decay (`-5`) unless directly mentioned, preventing stale backlog items from crowding out active work.
3. **Passive Notification Decay:**
   - When the primary signal is `notif.unread.subscribed` and the item is older than 3 days: `-3` per day, down to `-15`.

### 6.4 Deterministic Tie-Breaking

Scores are compared after rounding to the nearest `0.001`, so tasks whose `finalScore`s round to the same value tie. Rounding (rather than treating any two scores within `0.001` as equal) keeps ties transitive, so the order never depends on input order. Ties fall through, in order, to:
1. Higher `primarySignalScore` (true blocker beats accumulated minor signals).
2. Higher `deterministicScore` (when an AI refinement moved `finalScore`).
3. Human-authored activity before bot-authored activity.
4. More recent `lastHumanActivityAt ?? updatedAt`.
5. Smaller PR diff size (when both tasks have known diff stats).
6. Stable lexicographical order on `canonicalID` (guarantees zero jitter across refreshes).

### 6.5 Reasons & Urgency

Both are derived from `components`, so they can't disagree with the score.

- **Reasons:** the top 3 components that carry a `badgeText`. Positive components come before dampeners (so a dampener never takes slot #1), then larger `|delta|`, then signal ID. Severity comes from the signal's definition. A task with no badged component shows `Needs attention` (`fallback.open`, `info`).
- **Urgency (`RankedTask.urgency`):** computed across the primary signal and **every** component, not just the visible reasons:
  - `copilotWaiting` when `copilot.waiting_for_user` matched;
  - otherwise `criticalPR` when any matched signal's definition is `critical`;
  - otherwise `high` when any is `high` (including `mod.security_or_bounty`);
  - otherwise `standard`.

  Urgency drives the Stage 7 tier override and the Focus Card border (Copilot tint for `copilotWaiting`, blocker tint for `criticalPR`).

---

## 7. Focus Stability & Anti-Thrash Rules (Stage 7)

Rapid background refreshes should feel crisp, never disorienting. `WorkspaceCoordinator` applies `FocusStabilizer.stabilize` after ranking:

1. **Active Action Lock:** While the user has an open inline composer, confirmation sheet, or in-flight action (`actionState != .idle`) on the currently focused task, **pin the current task as #1** until the action completes or is cancelled. Queue updates apply cleanly beneath it.
2. **Switch Hysteresis (Passive Background Refresh):** During automatic background polling (`trigger == .background`; not an explicit manual `[↻]` refresh or post-action advance), only replace the currently displayed #1 task if a new contender beats it by at least **`+12` points** (`RankingTuning.passiveSwitchHysteresis`) *or* enters a higher critical tier: its `urgency` is at least `criticalPR` and above the focused task's (e.g., a new `waiting_for_user` Copilot session or CI failure arrives).
3. **Immediate Advance on User Action:** Completing a consequential action (Approve, Request Changes, Close, Mark Done on notification-only, Snooze, Skip, Assign to Copilot) immediately transitions to the next ranked task using the snappy directional spring animation (`Motion.cardSwap`) defined in [ui.md](./ui.md) and [design.md](./design.md).

---

## 8. Fast-Follow AI Tiering Specification (Stage 6)

AI prioritization is strictly **additive and optional**, executed through the hardened `AIPipelineExecuting` runtime defined in [ai.md](./ai.md) (which handles consent/org privacy policy, outbound secret scrubbing, untrusted-data framing, SHA-256 memoization, timeouts, and circuit breaking). Deterministic ranking always executes first and renders immediately.

> **Status:** `PipelineTaskAIRefiner` and `TaskAIRefinementGuardrails` are implemented and tested, but `WorkspaceCoordinator` doesn't invoke them yet. When it does, refinements must be applied before `FocusStabilizer` (Stage 7).

### Ranking-Specific Guardrails (Passed as `AIInferenceRequest.validateOutput`)
- AI **cannot** invent tasks, bypass `WorkspaceScope`, or resurrect filtered/snoozed/skipped items (closed-world ID allowlist validation rejects unknown IDs; duplicate IDs and non-finite deltas are rejected too).
- AI receives only a bounded **top-K** candidate list (`K = 8` for `.onDeviceSimple`; `K = 20` for `.remoteComplex`; `RankingTuning.aiLimits(for:)`).
- Every AI score adjustment is **clamped** (`±15` pts for `.onDeviceSimple`; `±25` pts for `.remoteComplex`), its rationale is trimmed to 140 characters, and it's appended as an `ai.refinement.*` `ScoreComponent` with `finalScore = deterministicScore + delta`; tasks are then re-sorted with `RankedTaskComparator`. Reasons and `deterministicScore` are unchanged.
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

Exposed in Settings (`⌘,`) so users can steer ranking without writing raw weights. A matched signal's weight resolves as:

```text
weight = (baseWeight + presetBoost) × toggleScale × userMultiplier
```

Presets and toggles are data on each signal's definition (`presetBoosts`, `toggle`); modifiers and time dynamics take only the user multiplier.

- **Presets** (Balanced, the default, uses the §6.1 baseline):

  | Signals | Unblock Team | Ship My PRs | Inbox Triage |
  | :--- | ---: | ---: | ---: |
  | `copilot.waiting_for_user`, `copilot.completed_review`, `copilot.failed` | — | `+10` | — |
  | `pr.workflows_awaiting_approval` | `+10` | `+10` | — |
  | `pr.authored.merge_conflict`, `pr.authored.ci_failing`, `pr.authored.changes_requested`, `pr.authored.unresolved_threads`, `pr.authored.ready_to_merge`, `pr.draft.ready_for_review` | — | `+15` | — |
  | `pr.authored.open` | — | `+10` | — |
  | `pr.review_requested.direct`, `pr.review_requested.team` | `+15` | — | — |
  | `mention.direct` | `+10` | — | — |
  | `issue.assigned`, `pr.assigned.open` | — | — | `+10` |
  | `notif.unread.author_or_comment`, `notif.unread.subscribed` | — | — | `+15` |

- **Boolean Toggles (from [design.md](./design.md)):**

  | Toggle | Signals | While off |
  | :--- | :--- | :--- |
  | Prioritize PR merge conflicts & failing CI checks (`prioritizePRBlockers`, default `on`) | `pr.workflows_awaiting_approval`, `pr.authored.merge_conflict`, `pr.authored.ci_failing`, `pr.authored.changes_requested`, `pr.authored.unresolved_threads` | weight `× 0.50` |
  | Prioritize Copilot sessions waiting for user / ready to review (`prioritizeCopilotSessions`, default `on`) | `copilot.*` | weight `× 0.45` |
  | Boost direct `@mentions` and review requests (`boostMentionsAndReviews`, default `on`) | `pr.review_requested.direct`, `pr.review_requested.team`, `mention.direct` | weight `× 0.70` |
  | Include draft PRs in queue (`includeDraftPRs`, default `on`, damped) | Eligibility gate (§5) | quiet drafts dropped |

- **Per-signal multipliers:** Settings › **Signals** lists every definition grouped by `RankingSignalGroup`; each takes a multiplier in `0.1×`–`2.0×` (step `0.1`, default `1.0×`). Only non-default multipliers are persisted (`preferences.ranking_policy`); unknown or retired signal IDs are ignored on decode.

---

## 10. Verification, Evaluation & Tuning

Because the engine is pure in `Domain`, every rule and edge case is verified with fast deterministic tests. Run them with `./macos/scripts/run-tests.sh` (or `make test`); plain `swift test` fails under Command Line Tools.

| Suite | Covers |
| :--- | :--- |
| `RuleBasedPrioritizerTests` | Golden ordering matrix and per-signal/modifier edge cases |
| `RankingPropertyTests` | Seeded invariants over 200 random queues: input-order independence, scope/deferral, `sum(components) == deterministicScore`, comparator strict weak ordering, AI cap, focus stabilizer |
| `RankingPolicyAndAITests` | Presets, toggles, multipliers, injected `RankingTuning`, urgency, AI guardrails, hysteresis tiers |
| `RankingRuleRegistryTests` | One rule per definition, signal vs modifier categories, suppressors ordered before the rules they suppress |
| `RankingSpecTests` | Weights and severities in §6.1 and §6.2 match the signal definitions |
| `TaskDeduplicatorTests` | Stage 2 merge rules |
| `FocusStabilityAndAIRefinerTests` (AppCore) | Hysteresis and tier promotion through `WorkspaceCoordinator`, AI refiner adapter |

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
   - Shuffled inputs produce identical rankings (seeded property tests).
   - Passive refresh within `+12` hysteresis does not swap the focused card.
   - Active composer lock prevents card swap mid-edit.
6. **AI guardrail tests (fast-follow):**
   - Mock AI provider returning out-of-range deltas is clamped; returning unknown/snoozed IDs is rejected; timeout falls back to deterministic order.

### Ongoing Tuning Loop (Living Spec Discipline)
- Track **local-only** diagnostics in `Storage` (never sent externally): when users consistently **Skip** or **Snooze** the #1 task for a given `signalID`, surface a summary in a future debug view so baseline weights in §6 can be iteratively tuned based on real usage. Weights change in `RankingSignalID+Definitions.swift`; thresholds in `RankingTuning`.

---

## 11. Code Map & Extending the Engine

All files live in `macos/Sources/Domain/Ranking/` unless noted.

| File | Role |
| :--- | :--- |
| `RuleBasedPrioritizer.swift` | `rank`: runs Stages 2–5 |
| `RuleBasedPrioritizer+Facts.swift` | `TaskFacts`, `PRFacts`, epic index, label/column markers |
| `RuleBasedPrioritizer+Eligibility.swift` | Stage 3 gate |
| `RuleBasedPrioritizer+Rules.swift` | Runs the rule registry with suppression |
| `RuleBasedPrioritizer+TimeDynamics.swift` | §6.3 |
| `RuleBasedPrioritizer+Scoring.swift` | Score composition and reason selection |
| `RankingRule.swift`, `RankingRule+Signals.swift`, `RankingRule+Modifiers.swift` | Rule type and the registry |
| `RankingSignalID.swift`, `RankingSignalID+Definitions.swift`, `RankingSignalDefinition.swift` | Signal IDs and their definitions |
| `RankingPolicy.swift` | Presets, toggles, multipliers, weight resolution |
| `RankingTuning.swift` | Thresholds, caps, and windows |
| `RankedTask.swift`, `TaskPrioritizing.swift` | Engine output and input contracts |
| `RankedTaskComparator.swift`, `FocusStabilizer.swift` | Tie-breaking (§6.4), urgency tiers and Stage 7 |
| `Domain/AI/TaskAIRefining.swift`, `AppCore/AI/PipelineTaskAIRefiner.swift` | Stage 6 |

**Adding a signal or modifier:**
1. Add a `RankingSignalID` case and its definition (weight, group, category, severity, preset boosts, toggle) in `RankingSignalID+Definitions.swift`.
2. Add one `RankingRule` in `RankingRule+Signals.swift` or `RankingRule+Modifiers.swift`, declaring `suppressedBy` instead of checking other signals in the match closure. Suppressors must come earlier in the registry.
3. If the rule needs a new derived value, add it to `TaskFacts`; put any new threshold in `RankingTuning`.
4. Give it an icon in `FocusCardView.symbolName` (the compiler flags a missing case).
5. Add its row to §6.1 or §6.2 (`RankingSpecTests` fails otherwise) and a golden test.

---

## 12. Open Questions & Change Log

### Open Questions to Revisit After Dogfooding
- Should urgent activity (e.g., new direct `@mention` or CI failure) optionally **wake a snoozed task early**, or should snoozes always be strictly respected until expiration? *(v1 default: strictly respect snooze.)*
- Should `Personal` ever offer an optional toggle for "Assigned to me across all repos" (e.g., OSS contributions outside owned orgs), or stay strictly owned-by-user? *(v1 decision: strictly repos owned by authenticated user.)*
- What exact `K` and prompt budget gives the best signal-to-noise ratio for Apple Foundation Models on Apple Silicon Macs?

### Change Log
- **v1.2 (2026-12-11):** Synced with the refactored engine: declarative `RankingRule` registry with declared suppression (§6.1.1), `TaskFacts`, signal definitions carrying severity/category/preset/toggle data, reasons and urgency derived from components (§6.5), and `RankingTuning`. Documented PR workflow approvals, draft-ready and parked/blocked/security signals in §3, exact presets and toggle scales (§9), the test suites (§10), and a code map (§11). Marked Stage 6 as implemented but not yet wired in.
- **v1.1 (2026-12-06):** Aligned Stage 6 AI refinement contracts (`TaskAIRefining` / `AICapabilityTier` / `AIExecutionOutcome`) with [ai.md](./ai.md)'s `AIPipelineExecuting` pipeline and clarified Reopen entry points for closed items.
- **v1 (2026-12-06):** Initial living specification covering the 7-stage pipeline, Swift `Domain` contracts, max-primary + bounded-additive deterministic scoring model, Copilot cloud agent & PR blocker signals, anti-thrash stability rules, and tiered fast-follow AI guardrails (Apple Foundation Models + Copilot SDK).
