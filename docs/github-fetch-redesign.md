# GitHub Fetch Redesign — Plan

> **Status:** Implemented — Phases 0–5 and 7 (cutover) done; Phase 6 (cross-workspace discovery) is optional and not started
> **Scope:** Rewrite how `GitHubAPI` groups, fetches, caches, and refreshes GitHub data for speed and efficiency: discovery vs. hydration, field tiers, query planning, incremental sync, and the storage/scheduler changes it needs
> **Related:** [github-data-inventory.md](./github-data-inventory.md) · [github-api.md](./github-api.md) · [storage.md](./storage.md) · [core.md](./core.md) · [prioritization-engine.md](./prioritization-engine.md)

---

## 1. Problem

Today every sync (default every 60 s) runs up to 6 searches per workspace, and **every search returns the full PR/issue fragment for every result**:

| Inefficiency | Evidence |
| :--- | :--- |
| **Heavy fields on every node, every sync** | 25 PR nodes took 10–11 s in a large org (HTTP `502`/`504`); 10 nodes take 4–7 s. `mergeStateStatus` alone costs ~0.4 s per PR. |
| **Unchanged data is re-fetched** | GraphQL search has no `ETag`/`304`; a PR untouched for a week is fully re-fetched 1,440×/day. |
| **The same PR is fetched several times** | A PR can match `authoredPRs`, `mentionedItems`, and `namespaceItems`; each search pulls the full fragment independently. |
| **Every field for every slice** | `reviewThreads`, `mergeable`, and check suites only matter for the viewer's own PRs ([inventory §11](./github-data-inventory.md#11-signal--field-reverse-index)), yet are fetched for review requests and mentions too. |
| **Timeouts compound** | A `502` is retried at the same size (another ~10 s), and timeouts count against GitHub's secondary rate limit. |
| **Focused card needs 4 round-trips** | REST PR detail + check-runs + comments + GraphQL actors. |
| **Workspace switch starts from zero** | Each `org:` scope is discovered and hydrated separately on first open. |

## 2. Goals & Budgets

| Metric | Before (large org, measured or estimated) | Target | After (Phase 7, `bench-sync.sh`) |
| :--- | :--- | :--- | :--- |
| Steady-state sync wall time (nothing changed) | 7–25 s (sequential pages per search) | **≤ 2 s** | 3.6–3.9 s median — **not met**. It equals the slowest concurrent search (`mentions:@me`, 2.4–3.9 s warm), a floor no search-based discovery can beat |
| Steady-state GraphQL requests per sync | 5–30 | **≤ 6** cheap discovery requests + hydration of changed nodes only | **5** ✅ (one per search) |
| Cold start to first ranked card | 10–25 s | **≤ 4 s** (top candidates hydrated first) | 4.1–4.6 s — just over |
| Largest single GraphQL request | 7–11 s | **≤ 4 s** (hard ceiling 6 s) | 3.1–3.9 s ✅, except one transient 7.2 s search in one of three runs |
| `502`/`504` timeouts | Frequent on large orgs | **0** in normal operation | **0** ✅ |
| Focused card enrichment | 4 requests | **1 request** (+ avatars) | **1** ✅ |

Measured against a large organization with 410 ranked tasks; full results in [github-api.md §5.5](./github-api.md#55-measured-sync-budgets).

---

## 3. Core Model: Discover → Plan → Hydrate → Refresh

```text
            ┌─────────────────────┐   cheap, all searches, first: 100
 1 DISCOVER │ Membership searches │──► NodeRef { id, kind, repo, number, updatedAt,
            └─────────────────────┘              state, isDraft, slices: Set<TaskSource> }
                       │
            ┌──────────▼──────────┐   diff vs. node cache (updatedAt + tier TTLs)
 2 PLAN     │  Hydration planner  │──► per-node field set = ∪ needs of its slices
            └─────────────────────┘    grouped by fragment profile, priority-ordered
                       │
            ┌──────────▼──────────┐   nodes(ids: [...]) batches, adaptive size,
 3 HYDRATE  │   Batched fetcher   │   bounded concurrency, split-on-timeout
            └─────────────────────┘
                       │
            ┌──────────▼──────────┐   volatile health (CI, mergeability) on TTL,
 4 REFRESH  │  Volatile refresher │   Event Streams invalidation, focused-first
            └─────────────────────┘
```

**Discovery** answers *which items exist and why they're mine*. **Hydration** answers *what state they're in*, only for items that are new or changed. Ranking and the UI read from a single normalized node cache; slice membership is stored separately.

---

## 4. Field Tiers

Every field in the [inventory](./github-data-inventory.md) is assigned to exactly one tier. Tiers define **when** a field is fetched.

| Tier | Refetch when | Fields |
| :--- | :--- | :--- |
| **T0 Identity** (discovery) | Every sync, in search results | `__typename`, `id`, `number`, `repository { owner { login } name isArchived }`, `state`, `isDraft`, `updatedAt` |
| **T1 Content** | Node is new, or `updatedAt` advanced | `title`, `url`, `author { login __typename }`, `labels`, `reviewRequests`, latest `comments` / `reviews` / commit activity, `additions` / `deletions`, `issueType` |
| **T2 Volatile health** | TTL or Event Streams invalidation (changes **don't** bump `updatedAt`) | `statusCheckRollup { state }` + failing count, `checkSuites` (`ACTION_REQUIRED`), `mergeable`, `mergeStateStatus` (candidates only), `reviewDecision`, `reviewThreads { isResolved }`, `issueDependenciesSummary { blockedBy }` |
| **T3 Slow metadata** | Long TTL (30 min) or manual refresh | `projectItems` Status (`read:project`), `repository.viewerPermission`, `parent` / epic ancestor chain |
| **T4 Focused only** | When the card becomes focused | `body`, `headRefName`/`baseRefName`, failing check **names**, last 10 comments with bodies, actors/timeline, avatars |

Tier placement follows the measured [`updatedAt` behavior](./github-api.md#updatedat-behavior): dependency edits, blocker closes, sub-issue links, commit statuses, review-thread resolution, and base-branch moves do **not** advance `updatedAt`, so those fields can't live in T1. `reviewDecision` is in T2 because whether approvals advance `updatedAt` is unmeasured; a stale approval would hide `pr.authored.approved_ready`.

### 4.1 Per-Slice Field Needs

Hydration fetches the **union** of needs across a node's slices (from [inventory §11](./github-data-inventory.md#11-signal--field-reverse-index)), so a review-request-only PR never pays for `reviewThreads` or `mergeable`. Implemented in Phase 1 as `WorkFieldProfile.search(_:includeProjectStatus:)` (`macos/Sources/GitHubAPI/Queries/WorkFields.swift`); work searches already use these profiles.

PR **core** is title, URL, author, labels, latest activity, and `additions`/`deletions` (cheap, and the card shows the diff for every PR). Issue **core** is title, URL, author, labels, and latest comment.

| Slice | T1 | T2 | T3 |
| :--- | :--- | :--- | :--- |
| Authored / assigned PR | Core | Checks + failing count, `mergeable`, `reviewDecision`, `reviewThreads`, check suites; `mergeStateStatus` only for ready-to-merge candidates (follow-up query) | Projects, `viewerPermission` |
| Review-requested PR | Core (`reviewRequests` via the `ReviewRequestSources` lookup, §5) | Checks + failing count (`mod.review_ci_failing`), check suites | Projects, `viewerPermission` |
| Mentioned PR | Core | Check suites | Projects, `viewerPermission` |
| Owned-repo PR (Personal) | Core | Same as authored (draft-ready + workflow approval apply) | Projects, `viewerPermission` |
| Assigned issue | Core, `issueType` | `issueDependenciesSummary` | Projects, `parent` chain |
| Mentioned / owned-repo issue | Core | `issueDependenciesSummary` | Projects, `parent` chain |

Check suites (with `viewerPermission`) are fetched for every PR because workflow approval applies to any PR the viewer can approve, and permission isn't known until the node is fetched. Every issue gets the `parent` chain because any issue under an assigned epic gets `mod.epic_sub_issue`.

### 4.2 Cheaper Selections

| Before | Replace with | Why | Status |
| :--- | :--- | :--- | :--- |
| `contexts(first: 50) { nodes { … } }` | `contexts(first: 1) { checkRunCountsByState { state count } statusContextCountsByState { state count } }` | Failing count without 50 nodes per PR | ✅ Phase 1 |
| `parent { … }` × 7 levels inline on every issue, every sync | Keep the inline chain, but only in T3 (30 min TTL) | Measured cheap (~35 ms per issue at 25), but sub-issue links don't advance `updatedAt`, so it needs a TTL rather than T1 | Tier assigned; TTL in Phase 4 |
| `author { avatarUrl }` on every node | Focused card only (T4) | Only the focused card shows avatars | Phase 5 (search avatars still gate focused enrichment and are cached) |
| `reviewThreads(first: 20)` on all PRs | Only on authored/assigned/owned PRs (T2) | Only `pr.authored.*` and draft-ready signals read it | ✅ Phase 1 |
| `reviewRequests(first: 20)` on all PRs | Only on review-requested PRs | Only review signals and the initiator use it | ✅ Phase 1 |
| `reviewDecision`, `mergeable` on all PRs | Only on authored/assigned/owned PRs | Only the viewer's own PRs' signals read them; `reviewDecision` is the costliest content field | ✅ Phase 1 |
| Decoded-but-unused fields ([inventory](./github-data-inventory.md)) | Remove from DTOs and selections | Smaller payloads, less decoding | ✅ Phase 1 |

---

## 5. Discovery Layer

1. **Cheap membership searches.** Keep one concurrent request per search (never alias-batched), but select **T0 only** with `first: 100`. T0 at `first: 100` measured 1.8–2.9 s warm (up to 4.6 s cold), flat in page size. One page covers almost every user; follow cursors only when `hasNextPage`.
2. **One membership index per sync.** Merge all search results into `NodeRef`s keyed by node `id`, each with `Set<TaskSource>`. Duplicates across searches are collapsed **before** hydration.
3. **Review-request type.** Direct vs. team review needs `reviewRequests`. Look it up only for review-requested PRs that are new to the slice or changed (see below).
4. **Cross-workspace discovery (optional, Phase 6).** Run the viewer-centric searches (`author:@me`, `assignee:@me`, `review-requested:@me`, `mentions:@me`) **without** an `org:` qualifier once, then partition locally by `repository.owner.login`. All workspaces come from one discovery pass, so switching workspaces is instant from cache. Keep per-org searches as a fallback when SSO filtering hides results (see §10).
5. **Search-index lag.** Search can lag writes by seconds to minutes. Discovery only decides *membership*; hydrated state always comes from `nodes(ids:)`, which is read-after-write consistent. After in-app actions, the write-through cache patch remains authoritative until discovery catches up.

**Implemented (Phases 3 and 7):**

- `GitHubSyncClient.discoverWork` runs every search concurrently with `WorkFieldProfile.discovery(_:)`: T0 only, at `first: 100`.
- A failed search leaves its cached membership untouched; the sync fails only if every search fails.
- **Review sources (Phase 7):** these came from selecting `reviewRequests` in the review search at `first: 50`, but in a large org that took two sequential 3+ s pages for 79 PRs. A single 100-node page with `reviewRequests` measured 5.2–5.7 s, versus 2.2–2.7 s identity-only. So discovery is identity-only, and a `ReviewRequestSources` `nodes(ids:)` lookup (concurrent batches of 25, ~0.3–1 s each) resolves sources. It covers only PRs that are new to the slice or whose `updatedAt` moved, using a per-account cache. A steady-state sync makes no lookups.

---

## 6. Hydration Planner & Batched Fetcher

1. **Diff.** For each `NodeRef`: hydrate T1 if new or `updatedAt` > cached `updatedAt`; schedule T2/T3 by TTL (§7).
2. **Group by profile.** Nodes with the same field set share a query document (e.g. `PRAuthoredHealth`, `PRReviewRequest`, `IssueAssigned`). Documents are generated from tier + slice needs, never hand-written per call.
3. **Cost model.** A request costs about `500 ms + perNodeMs × n` (fixed overhead measured in Phase 0). Each profile starts from the seed below and updates `perNodeMs` from observed latency (EWMA). Batch size = `floor((targetMs − 500) / perNodeMs)`, clamped `[3, 50]`, with `targetMs = 3,000`.

   | Profile | Seed `perNodeMs` (cold) | Initial batch |
   | :--- | ---: | ---: |
   | PR T1 content (text, `reviewDecision`, diff stats, latest activity) | 200 | 12 |
   | PR T1 `reviewRequests` | 25 | 50 |
   | PR T2 owner health | 80 | 31 |
   | PR T2 reviewer health | 55 | 45 |
   | PR T2 `mergeStateStatus` | 450 | 5 |
   | PR T3 (`viewerPermission`, Projects Status) | 15 | 50 |
   | Issue T1 content | 15 | 50 |
   | Issue T2/T3 (blockers, Projects Status, parent chain) | 30 | 50 |

   Seeds come from [github-api.md §5.4](./github-api.md#54-measured-graphql-costs-baseline). Points are not the constraint (every measured request cost 1–2 points); latency is.
4. **Adaptive sizing (AIMD).** A batch finishing in < 1.5 s grows the profile's size by 2; > 5 s halves it. A `502`/`504` **splits the batch in half and retries each half once** instead of repeating the same size.
5. **Bounded concurrency.** At most 3 GraphQL requests in flight per account (discovery + hydration combined) to stay clear of secondary rate limits; `RateLimitTracker` cooldowns still short-circuit.
6. **Priority order.** Rank `NodeRef`s with membership-only signals first (review requested, assigned, authored, mention), then hydrate in that order so the likely #1 task is fully hydrated in the first batch. Publish ranked results progressively after each batch (SWR), not only at the end.
7. **Cancellation.** Batches carry the workspace epoch; a workspace switch cancels in-flight batches for the old scope (existing epoch rule).

**Implemented (Phase 3)** in `HydrationPlanner` (`macos/Sources/AppCore/Support`) and `GitHubSyncClient.hydrateWork`, with these deviations:

- **Cost model:** `perNodeMs` is an EWMA (weight 0.3) of observed latency. There's no fixed "+2" growth step: fast batches lower the estimate, which grows the next batch. Phase 7 tightened it after measuring a large org, where per-PR latency for all tiers varied from 150 to 600 ms:
  - `targetMs` is 2,000 (was 3,000).
  - A batch slower than 3.5 s (was 5 s), or a timeout, at least doubles `perNodeMs`, halving the next batch.
  - The first batch of a sync is capped at 4 nodes so the top card hydrates in about 1 s.
- **Concurrency:** the cap of 3 applies to hydration. Discovery's ≤ 6 identity-only searches all run at once.
- **Split-on-timeout:** `502`/`503`/`504` or a client timeout splits the batch and retries each half once. Hydration requests aren't retried at the same size.
- **Progressive publish:** only on a cold start (no cached items). The queue re-ranks after each batch except the last, which the normal post-sync read publishes. Warm syncs publish once.
- **Project Status** is selected only when `read:project` was granted (see `GitHubAuthClient.canReadProjects`).

---

## 7. Volatile Refresh Policy (T2/T3)

T2 fields change without bumping `updatedAt` (a CI run finishing or the base branch moving), so they refresh on TTLs scaled by relevance:

| Node | T2 TTL | Notes |
| :--- | :--- | :--- |
| Focused #1 PR | Every sync (60 s), or immediately on an Event Streams event | Also refreshed by the T4 focused query |
| Top 10 ranked PRs with an open Event Stream | 10 min | Event Streams `check_suite.status.changed` / `merge_conflict` / `head.changed` invalidate T2 immediately |
| Viewer's PRs with `checksState == .pending` | 2 min | Catches CI finishing |
| Other viewer PRs | 10 min | |
| Review-requested / mentioned PRs | 15 min | Only checks state + check suites |
| Assigned issues' blockers (`issueDependenciesSummary`) | 10 min | Closing a blocker doesn't advance the blocked issue's `updatedAt` |
| T3 (projects, permissions, ancestors) | 30 min | Manual refresh (`⌘R`) forces T2 + T3 for the active workspace |

T2 refreshes for many nodes are batched like hydration (§6). `mergeStateStatus` stays limited to ready-to-merge candidates (open, not draft, `MERGEABLE`, `APPROVED`, checks `SUCCESS`).

**Implemented (Phase 4)** in `HydrationPolicy` / `HydrationPlanner` (`macos/Sources/AppCore/Support`), `SyncScheduler`, and `WorkspaceCoordinator+VolatileRefresh.swift`:

- **TTL precedence:** focused #1 (60 s) → PRs with a *connected* Event Stream (10 min) → issues (10 min) → the viewer's PRs (authored, assigned, Personal-repo): 2 min while cached checks are `pending`, else 10 min → review-requested and mentioned PRs (15 min). Streams are capped at 5, not 10, by `EventStreamCoordinator`. A streamed PR with pending checks uses the 10 min TTL, since `check_suite.status.changed` reports CI finishing.
- **Tolerance:** a tier is due 10 s before its TTL, so a 60 s sync that lands a moment early still refreshes the focused PR.
- **Between syncs:** `SyncScheduler` asks for the earliest due tier and runs a volatile-only refresh (no discovery) when it lands at least 15 s before the next full sync. Ticks are ≥ 30 s apart and skipped during backoff, cooldown, or an in-flight full sync. Tiers never fetched don't schedule ticks; the next full sync retries them.
- **Event Streams:** the 1 s debounce coalesces event types, and the PR re-hydrates only `.volatile` in one `nodes(ids:)` request, plus `.content` for `head.changed`. Every hydration also selects identity fields, so `state.changed` (closed/merged) needs nothing more, and a bumped `updatedAt` marks content stale for the next sync. PRs not in the latest discovery (e.g. notification-only) keep the full `SinglePullRequestRefresh`. A ready-to-merge candidate still adds the `PullRequestMergeStates` follow-up.
- A node whose content changed also gets T2, and manual refresh forces T2 + T3 (unchanged from Phase 3).

---

## 8. Storage Changes

Today `cached_source_entities` stores a **full copy of each item per `(scope_key, source_kind)`**, so a PR in three slices is stored, written, and merged three times.

| New table | Key | Contents |
| :--- | :--- | :--- |
| `nodes` | `canonical_id` (GraphQL `node_id` unique) | Normalized item: one column per field, grouped by `FieldTier`, with `identity_fetched_at`, `content_fetched_at` (+ `content_updated_at`), `volatile_fetched_at`, `slow_metadata_fetched_at` |
| `node_memberships` | `(scope_key, source_kind, canonical_id)` | Slice membership plus that slice's `TaskSource`s; replaced atomically per discovered slice (prunes ghosts); `isTruncated` keeps the previous set |
| `node_ancestors` | `child_canonical_id` | Parent `canonical_id` (epic chain resolution) |

- **Implemented in Phase 2** (migration `v7_normalized_nodes`, `NodeCacheStore` in `macos/Sources/Storage`; see [storage.md](./storage.md#nodes-node_memberships-node_ancestors--normalized-issuepr-cache-fetch-redesign)). `FieldTier` moved to `Domain` so `GitHubAPI` and `Storage` share it.
- Keyed by `canonical_id` because every existing consumer (ranking, snoozes, patches, Event Streams) already keys on it; `node_id` is stored for `nodes(ids:)` hydration and to replace the row when an item is transferred or renamed.
- Notifications and Copilot tasks keep their own slices in `cached_source_entities` (they have no node ID) and merge with nodes by canonical ID through `TaskDeduplicator` on read, preserving deduplication.
- **Phase 3 cutover (done):** work searches write through `applyDiscovery` + `upsertNodes` instead of `applySourceSync`. Migration `v8_work_searches_to_nodes` deletes work-search rows from `cached_source_entities` (notification and Copilot observations stay), so the first launch after upgrading is a cold start. The write-through patches (`setOpenState`, `markReviewed`, `markWorkflowsApproved`, `recordCommented`, `updateCachedPullRequest`) now update `nodes` too.
- `SourceKind` raw values stay stable (persisted).

---

## 9. Other Request Consolidation

| Today | Plan |
| :--- | :--- |
| Focused PR: `GET /pulls/{n}` + `GET …/check-runs` + `GET …/issues/{n}/comments` + GraphQL actors | ✅ Phase 5. One GraphQL `FocusedPullRequest` query: `body`, `headRefName`, `baseRefName`, `headRefOid`, `mergeable`, `mergeStateStatus`, `statusCheckRollup.contexts { ... on CheckRun { name conclusion detailsUrl } }` (failing only, client-filtered), `comments(last: 10) { author body updatedAt url }`, `reviews(states: CHANGES_REQUESTED)`, `timelineItems` |
| Focused issue: GraphQL actors + REST comments | ✅ Phase 5. One GraphQL `FocusedIssue` query (comments only for direct mentions, as before) |
| `GET /notifications` | Keep (REST only; already `304`-conditional) |
| `GET /agents/tasks` | Keep; confirm `ETag`/`304` support and send `If-None-Match` |
| `PullRequestMergeOptions`, `PullRequestPendingWorkflows`, `RepoCopilotCapability` | Keep (on-demand, already single requests) |

---

## 10. Risks & Validation

| Risk | Mitigation / validation |
| :--- | :--- |
| `updatedAt` may not advance for some T1 changes | **Measured in Phase 0**: dependency, sub-issue, commit status, thread resolution, and base-branch changes don't advance it, and are now in T2/T3. Still untested: Projects Status moves, issue type changes, review requests, and approvals (`reviewDecision` moved to T2 until measured) |
| `nodes(ids:)` per-node cost equals search per-node cost | Expected: savings come from fetching fewer nodes and fewer fields, not cheaper nodes. Measure in Phase 0 |
| Unscoped search silently omits SSO-protected orgs | Detect `FORBIDDEN`/SSO errors and `X-GitHub-SSO`; fall back to per-org discovery for affected orgs; keep the SSO banner |
| More, smaller requests could trip secondary limits | Concurrency cap 3, adaptive batches, and steady-state request count drops overall |
| Search returns at most 1,000 results | Viewer-centric searches are far below this; `isTruncated` keeps cached slices if hit |
| Behavior regressions in ranking | Golden ranking fixtures: the same inputs must rank identically through old and new fetch paths before the old path is removed |

---

## 11. Phased Delivery

| Phase | Deliverable | Exit criteria |
| :--- | :--- | :--- |
| **0. Measure** ✅ | `macos/scripts/bench-graphql.sh` (read-only) times T0 discovery and each profile via `nodes(ids:)`, cold and warm; `macos/scripts/bench-updated-at.sh` (sandbox writes) records which changes advance `updatedAt`. GraphQL requests log node count and cost in the Activity Log. | Done: baseline in [github-api.md §5.4](./github-api.md#54-measured-graphql-costs-baseline); tiers and cost seeds updated above |
| **1. Field model** ✅ | `FieldTier`, `WorkField`, and `WorkFieldProfile` (`WorkFields.swift`); generated documents for work searches, `nodes(ids:)` batches, and the single-PR refresh; DTO cleanup; cheaper selections (§4.2). Work searches use per-slice profiles now. | Done: `WorkFieldsTests` cover each slice's document, the `read:project` gate, and that every field is fetched; every generated document validated live against a large org and decoded by the app's mappers |
| **2. Storage** ✅ | `nodes`, `node_memberships`, `node_ancestors` (migration `v7_normalized_nodes`); `NodeCacheStore` with tier-scoped writes and fetch state; snapshot reads merge nodes with notification/Copilot observations. Work-search rows leave `cached_source_entities` at the Phase 3 cutover (§8). | Done: `NodeCacheTests` cover atomic membership replacement, ghost pruning, truncation preservation, tier-scoped writes and stale-content detection, parent chains, and dedup with notifications/Copilot; migration verified on a copy of a real cache |
| **3. Discovery + hydration** ✅ | T0 discovery, planner, batched fetcher with cost model, adaptive sizing, split-on-timeout, concurrency cap, progressive publish; cutover to the node cache (§5–§8 list deviations) | Done: `WorkFetchPipelineTests` rank the legacy search path and discover + hydrate identically, show a steady-state sync is discovery only (≤ 6 requests), and that changed or TTL-expired nodes alone re-hydrate; `WorkHydrationTests` and `HydrationPlannerTests` cover discovery mapping, split-on-timeout, TTLs, and priority. The old search path was kept as the golden reference until Phase 7 |
| **4. Volatile refresh** ✅ | T2/T3 TTL policy (§7) in `HydrationPlanner`; volatile-only ticks in `SyncScheduler`; Event Streams events re-hydrate only the tiers they change | Done: `HydrationPlannerTests` check each TTL just before and at its due time, slow metadata, manual refresh, and the next due date; `schedulerVolatileRefreshTicks` uses `TestClock` to show volatile ticks run between full syncs without delaying them; `WorkFetchPipelineTests` shows pending-checks and focused TTLs, a volatile-only refresh with no discovery, and a check-suite event as exactly one `nodes(ids:)` request with no content fields |
| **5. Focused consolidation** ✅ | `FocusedPullRequest` / `FocusedIssue` GraphQL queries (`fetchFocusedTask`) replace the REST PR, check-runs, and comments reads and the actors query | Done: one request per card (`GitHubEnrichmentTests`, `focusedTaskCallCount`); merge state maps exactly like REST for every state; validated live against a public repository, where branches, head SHA, merge state, and failing check names and URLs matched REST. Two intended differences: comments are now the newest 10 (REST returned the oldest 10, so busy threads showed a stale "latest comment"), and bot comment logins keep REST's `[bot]` suffix |
| **6. Cross-workspace discovery** *(optional)* | Unscoped viewer searches partitioned by owner; per-org SSO fallback | Workspace switch renders from cache with 0 discovery requests |
| **7. Cutover** ✅ | Remove the old search fragment path; update [github-api.md](./github-api.md), [storage.md](./storage.md), [core.md](./core.md), and [github-data-inventory.md](./github-data-inventory.md) | **Done:**<br>• Removed `fetchWorkspaceWork`, `WorkspaceWorkSearch`, and its page size. `WorkFieldProfile.search` is now `slice`. `WorkspaceWorkBatch` moved to `TestSupport` as fixture input.<br>• `GitHubSyncClientTests` run their search fixtures through discover → hydrate, and the pipeline test pins the golden ranking.<br>• `macos/scripts/bench-sync.sh` measures the §2 budgets with the app's real sync path. The first run missed four budgets and led to identity-only review discovery plus the source lookup, and to tighter batch sizing.<br>• **Final results:** requests, timeouts, and focused card met; the largest request met except one transient 7.2 s search; first card 4.1–4.6 s, just over. Steady-state wall time (3.6–3.9 s) can't reach 2 s while discovery is search-based (see §12) |

Phases 1–2 can proceed in parallel; 3 depends on both; 4 and 5 depend on 3; 6 is independent after 3.

---

## 12. Decisions Needed

1. **Cross-workspace discovery (Phase 6):** worth the SSO edge cases for instant workspace switching?
2. **CI freshness:** is up to 10 minutes of staleness acceptable for non-focused PRs without an Event Stream, or should the pending-checks TTL apply more broadly? Phase 4 implements the table as written (2 min only for the viewer's PRs with pending checks).
3. **Progressive rendering:** should the queue re-rank as each hydration batch lands (faster first card, possible reordering), or publish once per sync? Phase 3 re-ranks per batch only on a cold start.
4. **Steady-state budget:** GitHub's search latency (1.6–3.9 s warm per search, measured) makes the ≤ 2 s target unreachable while discovery is search-based. Options: accept ≈ the slowest search (~3–4 s), or reduce how often the slowest searches run, e.g. checking `mentions:@me` on a longer interval since notifications already report new mentions.
5. **Cold first card:** 4.1–4.6 s today. Reaching ≤ 4 s reliably needs hydration to start per search as each one returns, instead of after all discovery. That's a pipeline change in `syncGraphQLWork`.
