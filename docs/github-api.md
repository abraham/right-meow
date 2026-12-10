# GitHub API Client — Living Specification

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** `GitHubAPI` boundary (OAuth device flow, REST & GraphQL clients, pagination, rate limiting, DTO-to-Domain mapping, & write actions)
> **Related:** [architecture.md](./architecture.md) · [github-auth.md](./github-auth.md) · [github-data-inventory.md](./github-data-inventory.md) · [design.md](./design.md) · [prioritization-engine.md](./prioritization-engine.md) · [storage.md](./storage.md)

---

## 1. Purpose & Design Goals

The `GitHubAPI` module is the sole boundary that communicates with `github.com` and `api.github.com`. It hides REST/GraphQL wire formats, pagination, rate-limit headers, SAML SSO errors, and preview API quirks behind clean `Sendable` Swift protocols returning `Domain` types.

### Goals
1. **Strict isolation:** `GitHubAPI` imports `Domain` (and `Foundation` only). It never imports SwiftUI, SQLite/GRDB, or Keychain directly; tokens and HTTP validators are injected via lightweight closures/protocols.
2. **Minimal round-trips & rate-limit efficiency:** Batch issue/PR/review/mention discovery + PR health signals into a single GraphQL query per workspace, and use `ETag` / `If-Modified-Since` conditional headers on all REST reads so unchanged polls cost **0** primary rate-limit points.
3. **Graceful partial failures:** Each logical source (GraphQL work items, REST notifications, Copilot cloud agent tasks) executes independently so an SSO restriction, rate limit, or Copilot preview `403`/`404` degrades cleanly into partial results instead of blanking the screen.
4. **Safe, non-duplicating mutations:** Read queries support bounded retry with jitter on transient `5xx`/network errors; write mutations (`POST`/`PATCH`) **never** auto-retry to avoid duplicate comments, PR reviews, or Copilot tasks.
5. **First-class observability:** Every HTTP/GraphQL call emits a sanitized `APITraceEvent` (endpoint/operation, status, latency, `304` hit, rate-limit remaining, redacted error) to feed the toggleable Activity Log sidebar.
6. **100% offline-testable:** All network I/O flows through an injectable `HTTPTransport` protocol so unit tests run against recorded fixtures with zero live GitHub calls.

---

## 2. Internal Module Layout

```text
GitHubAPI/
├── Transport/
│   ├── HTTPTransport.swift            // URLSession abstraction (mockable in tests)
│   ├── GitHubRequestExecutor.swift    // Auth headers, API version, ETag/304, rate-limit & SSO parsing, tracing
│   ├── Pagination.swift               // RFC 8288 Link header parser + GraphQL cursor helper
│   └── RateLimitTracker.swift         // Actor tracking REST core/search & GraphQL budgets
├── Auth/
│   └── GitHubAuthClient.swift         // OAuth Device Flow + /user + /user/orgs
├── Clients/
│   ├── GitHubSyncClient.swift         // Work searches; +Hydration (discovery + nodes(ids:) hydration),
│   │                                  // +ConditionalFeeds, +Enrichment extensions
│   └── GitHubActionClient.swift       // All v1 in-app write actions
├── Queries/
│   ├── WorkFields.swift               // FieldTier-tagged fields + per-search/discovery/hydration profiles
│   └── GitHubGraphQLQueries.swift     // WorkspaceDiscovery pages, nodes(ids:) batches, focused-card queries,
│                                      // RepoCopilotCapability (suggestedActors(capabilities: [CAN_BE_ASSIGNED]))
├── DTOs/                              // Decodable wire structs (internal only; never leaked)
├── Mappers/                           // Pure DTO -> Domain / NormalizedSourceItem mappers
└── Errors/
    └── GitHubAPIError.swift           // Typed domain-friendly error taxonomy
```

---

## 3. Wire Conventions & Standard Headers

All requests to `https://api.github.com` send:

| Header | Value | Purpose |
| :--- | :--- | :--- |
| `Accept` | `application/vnd.github+json` | Stable REST v3 JSON representation |
| `X-GitHub-Api-Version` | `2022-11-28` | Pinned REST API contract version |
| `Authorization` | `Bearer <token>` | User-to-server OAuth token (injected by executor, never logged) |
| `User-Agent` | `RightMeow/<appVersion> (macOS)` | Required by GitHub API policy |
| `If-None-Match` | `<etag>` (when cached) | Conditional GET (`304 Not Modified` = 0 rate-limit cost) |
| `If-Modified-Since` | `<last-modified>` (when cached) | Conditional GET for `/notifications` |
| `GraphQL-Features` | `coding_agent_model_selection` | Sent only on GraphQL Copilot assignment mutations (if used) |

### OAuth Device Flow Endpoints (`https://github.com`)
Requests to `github.com/login/...` send `Accept: application/json` and `Content-Type: application/x-www-form-urlencoded` (no `Authorization` header).

---

## 4. Endpoint Catalog & Usage

### 4.1 Authentication & Workspace Discovery

| Purpose | Method & Endpoint | Key Parameters / Notes |
| :--- | :--- | :--- |
| **Start Device Flow** | `POST https://github.com/login/device/code` | `client_id`, `scope=repo notifications read:org read:project`. Returns `device_code`, `user_code`, `verification_uri`, `expires_in`, `interval`. |
| **Poll Device Token** | `POST https://github.com/login/oauth/access_token` | `client_id`, `device_code`, `grant_type=urn:ietf:params:oauth:grant-type:device_code`. Handle `authorization_pending`, `slow_down` (add `+5s` to poll interval), `expired_token`, `access_denied`. |
| **Authenticated User** | `GET /user` | Verifies token validity, fetches `login`, `id`, `name`, `avatar_url`, and records `X-OAuth-Scopes` header. |
| **List Organizations** | `GET /user/orgs?per_page=100` | Paginated via `Link` header. Feeds the header Workspace Switcher alongside `Personal (<user.login>)`. |

---

### 4.2 Workspace Data Collection (Read Sources)

Each workspace refresh runs **3 independent concurrent source groups** (`async let` / `TaskGroup`) scoped to either `Personal` (`user:<login>`) or `Org` (`org:<org>`):

#### Group A — Issues, PRs, Review Requests, & Mentions (Concurrent GraphQL Searches)
- **Endpoint:** `POST https://api.github.com/graphql`
- **Why GraphQL instead of REST `/search/issues`?**
  - REST Search has a tight **30 req/min** cap and returns no PR mergeability, CI rollup, or review decision—forcing `N` extra REST calls per PR.
  - GraphQL search returns open work items *and* inline `PRHealth` together (typically 1–3 GraphQL points per request out of 5,000/hr).
  - **One request per search, sent concurrently.** GitHub runs the aliased searches of a single query one after another and aborts any query past **10 s** with HTTP `502`. The old single 5–6-alias query did exactly that: about 4.6 s for Organization, and more than 10 s (502) once Personal added `namespaceItems`. Concurrent single-search requests finish in a few seconds (measured: Personal ~4.4 s wall). Each request keeps its alias name (`authoredPRs: search(...)`) so one response DTO decodes every search.
  - **PR nodes are expensive on large repos.** In large orgs, 25 full PRs per page took 10–11 s even without `mergeStateStatus` (HTTP `502`/`504`, and the timeouts tripped GitHub's secondary rate limit); `mergeStateStatus` alone on 25 PRs exceeded 10 s because GitHub evaluates branch protection per PR. So searches select identity fields only, state is fetched per node in latency-sized batches, and `mergeStateStatus` is never searched (see below).
  - **Discover, then hydrate** ([github-fetch-redesign.md §5–§7](./github-fetch-redesign.md#5-discovery-layer)). Each sync runs the searches below concurrently as `WorkspaceDiscovery`, selecting identity fields only (`WorkFieldProfile.discovery(_:)`: `id`, `number`, `state`, `isDraft`, `updatedAt`, `repository`) at `first: 100`.
    - **Review sources:** whether a review request went to the viewer directly or to which teams comes from a separate `ReviewRequestSources` `nodes(ids:)` lookup of `reviewRequests(first: 20)`, in concurrent batches of 25. It covers only review-requested PRs that are new to the slice or whose `updatedAt` moved; the rest reuse sources cached per account, and a failed lookup keeps them too. Selecting `reviewRequests` in the search itself measured 5.2–5.7 s for 79 PRs, versus 2.2–2.7 s identity-only.
    - **Planning:** `HydrationPlanner` (AppCore) compares each node's `updatedAt` and per-tier fetch times in the node cache, and requests only the tiers that are new, changed, or past their TTL.
    - **Hydration:** `GitHubSyncClient.hydrateWork` fetches them as `WorkHydration` `nodes(ids:)` batches, likely-top tasks first. Batches are sized from a per-profile latency estimate (target ~2 s, 3–50 nodes), with the first batch of a sync capped at 4 so the top card lands quickly. At most 3 are in flight, and a batch that times out is split in half.
    - A sync where nothing changed sends only the discovery requests.
  - A node's hydration selection is the union of its slices' fields below, restricted to the tiers being fetched (`WorkFieldProfile.hydration(kind:slices:tiers:includeProjectStatus:)`).
  - A failed search (e.g. a `502` after retries) becomes a partial warning and its cached membership is kept. A failed hydration batch leaves those nodes' cached fields until the next sync. The sync only fails when every search fails, or on `401`.
- **Scoped Search Aliases (`<scope>` = `user:<login>` for Personal, `org:<org>` for Organization):**
  1. `authoredPRs`: `is:pr is:open archived:false author:@me <scope> sort:updated-desc`
  2. `assignedPRs`: `is:pr is:open archived:false assignee:@me <scope> sort:updated-desc`
  3. `reviewRequestedPRs`: `is:pr is:open archived:false review-requested:@me <scope> sort:updated-desc`
  4. `assignedIssues`: `is:issue is:open archived:false assignee:@me <scope> sort:updated-desc`
  5. `mentionedItems`: `is:open archived:false mentions:@me <scope> sort:updated-desc`
  6. `namespaceItems` *(Personal workspace only)*: `is:open archived:false user:<login> sort:updated-desc` — includes all open issues and pull requests opened on repositories in the user's personal namespace.
- **Generated field selections.** Selections are not hand-written: `WorkFields.swift` defines every issue/PR field as a `WorkField` with a `FieldTier` (identity, content, volatile, slow metadata; see [github-fetch-redesign.md §4](./github-fetch-redesign.md#4-field-tiers)), and `WorkFieldProfile.slice(_:includeProjectStatus:)` lists the fields each slice's signals read. `GitHubGraphQLQueries.selection(for:)` turns a profile into `__typename` plus one inline fragment per node kind; overlapping parents (`repository { … }`, `commits(last: 1) { … }`) are merged by GraphQL.
  - **Every PR:** `id`, `number`, `state`, `isDraft`, `updatedAt`, `repository { name isArchived owner { login } viewerPermission }`, `title`, `url`, `author { login __typename avatarUrl(size: 64) }` (bots via `__typename == "Bot"`), `labels(first: 20)`, latest activity (`comments(last: 1)`, `reviews(last: 1)`, `commits(last: 1) { commit { committedDate author } }`), `additions`/`deletions`, and `checkSuites(first: 20) { conclusion workflowRun { databaseId } }` (counts `ACTION_REQUIRED` runs when `viewerPermission` is `WRITE`/`MAINTAIN`/`ADMIN`).
  - **Authored, assigned, and Personal-namespace PRs** add `reviewDecision` (volatile tier: approvals aren't known to advance `updatedAt`), `mergeable` (`MERGEABLE` | `CONFLICTING` | `UNKNOWN`), `reviewThreads(first: 20) { isResolved }`, and the check rollup `statusCheckRollup { state contexts(first: 1) { checkRunCountsByState { state count } statusContextCountsByState { state count } } }` (aggregate counts give the failing count without 50 context nodes per PR).
  - **Review-requested PRs** add the check rollup, and their `reviewRequests(first: 20)` (direct user request vs. team-only request) comes from the `ReviewRequestSources` lookup above; they skip `reviewDecision`, `mergeable`, and `reviewThreads`, which only the viewer's own PRs use.
  - **Mentioned PRs** get only the every-PR fields.
  - **Every issue:** `id`, `number`, `state`, `updatedAt`, `repository`, `title`, `url`, `author`, `labels(first: 20)`, `comments(last: 1)`, `issueDependenciesSummary { blockedBy }`, and the nested `parent { number repository { name owner { login } } }` chain (up to 7 ancestors, for epic sub-issues). **Assigned issues** add `issueType { name }`.
  - **`mergeStateStatus`** (`CLEAN` | `DIRTY` | `BEHIND` | `BLOCKED` | `UNSTABLE`) is **never** searched. After each hydration batch that fetched PR volatile fields, `GitHubSyncClient` resolves it only for PRs where it changes an outcome (open, not draft, `MERGEABLE`, `APPROVED`, checks `SUCCESS`, i.e. "Ready to merge" candidates; 2 of 21 PRs in a large org) with `GitHubGraphQLQueries.nodes(ids:profile: .mergeStates)` in batches of 5 (`mergeStateBatchSize`). This lookup is best-effort; unresolved `MERGEABLE` PRs map to `.unknown(reason: "merge_state_unresolved")` and never look mergeable. The focused #1 card's Merge button uses the REST `mergeable_state` from focused enrichment instead. The targeted single-PR refetch (`WorkFieldProfile.singlePullRequest`) requests every PR field, including `mergeStateStatus`.
- **Projects (v2) Status column:** `projectItems(first: 10, includeArchived: false) { nodes { status: fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } } } }`, mapped with labels into `TaskItem.workflow` for the `mod.parked` dampener. It is requested **only when the stored session's scopes include `read:project` (or `project`)**. `projectItems` is non-null, so querying it without the scope makes GitHub null the whole issue/PR node. Tokens granted before `read:project` was added keep syncing with labels only until the user signs in again.
- **Rate Limit Introspection:** Include `rateLimit { cost remaining resetAt }` in every GraphQL query.
- **Lazy `mergeable == UNKNOWN` Handling:** GitHub computes PR mergeability asynchronously on first read; map `UNKNOWN` to `SignalAvailability.unknown(reason: "computing")` (never treat as a merge conflict) and re-check once if the PR becomes the focused #1 task.

#### Group B — Notifications (REST)
- **Endpoint:** `GET /notifications?all=false&participating=false&per_page=50`
- **Conditional Caching:** Always pass `If-Modified-Since` from `HTTPValidatorStore`; honor `X-Poll-Interval` (minimum 60s). `304 Not Modified` updates timestamps at zero rate-limit cost.
- **Workspace Filtering:** Because `/notifications` is account-wide, `GitHubAPI` parses `repository.owner.login` and retains items matching the active `WorkspaceScope` (while still optionally caching all returned notifications per scope in `Storage` so switching workspaces is free!).
- **Canonical Entity Resolution:** Parse `subject.url` (e.g., `/repos/{owner}/{repo}/pulls/418` or `/issues/884`) into `(owner, repo, kind, number)` so notifications deduplicate seamlessly with Group A items. Preserve `id` as `notificationThreadID` for the in-app **Mark Done** action (and automatic mark-done when handling a task).

#### Group C — Copilot Cloud Agent Tasks / Sessions (REST — Public Preview)
- **Endpoints:**
  - `GET /agents/tasks` (list authenticated user's cloud agent tasks across repositories; filter to active `WorkspaceScope` by repository owner).
  - `GET /agents/repos/{owner}/{repo}/tasks/{task_id}` (refresh details for a focused `waiting_for_user` / `in_progress` / `completed` / `failed` task).
- **Auth & Preview Resilience:**
  - Uses the same user-to-server OAuth token (`Authorization: Bearer <token>`).
  - Maps `state` (`queued`, `in_progress`, `waiting_for_user`, `completed`, `failed`, `idle`, `timed_out`, `cancelled`) and any linked PR/issue references for deduplication.
  - Because this API is in public preview and requires Copilot access/org policy enablement, `403`/`404` on `/agents/tasks` is recorded as a non-fatal source warning in `source_sync_state` rather than failing the workspace sync.

#### Focused #1 Task Detail Enrichment (Lazy On-Demand)
To avoid burning rate limits on queued items `#2..N`, richer context is fetched lazily only when an item is displayed as the focused `#1` card (and cached in `Storage` / `ArtifactBlobStore`):
- **One query per card** (`GitHubSyncClient.fetchFocusedTask`):
  - **PRs:** GraphQL `FocusedPullRequest` returns:
    - `body`, `headRefName`, `baseRefName`, `headRefOid`
    - `mergeable` + `mergeStateStatus`, mapped exactly like REST `mergeable` / `mergeable_state`. This drives the Merge button.
    - the head commit's `statusCheckRollup.contexts(first: 50) { ... on CheckRun { name status conclusion detailsUrl url } }`, keeping only runs that concluded `FAILURE`, `TIMED_OUT`, `CANCELLED`, `ACTION_REQUIRED`, or `STARTUP_FAILURE` (e.g. `swift-test (macOS 26), lint-check`)
    - `comments(last: 10)`
    - the actor fields below.
  - **Issues:** GraphQL `FocusedIssue` returns `body`, the actor fields, and `comments(last: 10)` only for direct mentions.
- **Author & task initiator:** both queries select `author { login __typename avatarUrl(size: 64) }` and `timelineItems` (`REVIEW_REQUESTED_EVENT`, `ASSIGNED_EVENT`); PRs also select `reviews(states: [CHANGES_REQUESTED])`. Together these identify who brought the task to the current user: review requester, assigner, change requester, or mentioning commenter.
- **Avatars:** avatar images are fetched without an `Authorization` header from allowed HTTPS GitHub avatar hosts and cached in memory.
- **Comments:** `comments(last: 10)` returns the newest comments. REST `GET /repos/{o}/{r}/issues/{n}/comments` ignores `sort`/`direction` and returns the oldest. GraphQL omits the `[bot]` suffix from bot logins, so it's added back to match REST and github.com.
- **Repo Copilot Capability & Custom Agents (Cached 24h):** `POST /graphql` querying:
  ```graphql
  query RepoCopilotCapability($owner: String!, $name: String!) {
    repository(owner: $owner, name: $name) {
      id
      defaultBranchRef { name }
      suggestedActors(capabilities: [CAN_BE_ASSIGNED], first: 100) {
        nodes {
          login
          __typename
          ... on Bot { id }
        }
      }
      customAgentsTree: object(expression: "HEAD:.github/agents") {
        ... on Tree {
          entries { name }
        }
      }
    }
  }
  ```
  - Copilot cloud agent is available on the repo iff `suggestedActors.nodes` contains `login == "copilot-swe-agent"`.
  - **Custom agents picker:** Extract identifiers from `customAgentsTree.entries` by stripping `.agent.md` (or `.md`) from filenames (e.g., `performance-optimizer.agent.md` → `performance-optimizer`). Because org/enterprise custom agents may also reside in `.github-private`, the UI picker allows optional free-text override alongside discovered repo agents.
- **Copilot Delegation Picker Data Sources (Lazy On-Demand):**
  - **Target repository picker** (used when starting a standalone task from Inbox Zero or targeting another repo):
    - `Personal`: `GET /user/repos?affiliation=owner&sort=pushed&per_page=50` (conditional `ETag`, 1h TTL).
    - `Organization`: `GET /orgs/{org}/repos?sort=pushed&per_page=50` (conditional `ETag`, 1h TTL).
    - Pre-populated instantaneously from repositories already present in `cached_entities`.
  - **Base branch picker:** Pre-selected immediately to `defaultBranchRef.name`; opening the branch dropdown lazily fetches `GET /repos/{owner}/{repo}/branches?per_page=50` (conditional `ETag`, 15m TTL).
  - **Model picker:** Defaults to **`Auto (default)`** (omits `model` in the API payload so GitHub selects automatically). Because allowed models depend on the user's Copilot plan and organization policies and no public `/agents/models` discovery endpoint exists, the picker pairs `Auto` with a curated list of documented model IDs plus optional free-text entry; `400`/`422` responses surface org/plan model restrictions clearly in the sheet.

---

### 4.3 In-App Write Actions (`GitHubActionClient`)

Every write action requires explicit user invocation (with UI confirmation for consequential actions per [design.md](./design.md)), performs **no automatic retries**, and returns a typed result so `AppCore` can immediately apply the matching write-through cache patch.

| In-App Action | Method & Endpoint | Request Body / Notes | Success Status |
| :--- | :--- | :--- | :---: |
| **Add Comment** (Issue or PR) | `POST /repos/{owner}/{repo}/issues/{number}/comments` | `{ "body": "<markdown>" }` | `201` |
| **Close Issue** | `PATCH /repos/{owner}/{repo}/issues/{number}` | `{ "state": "closed", "state_reason": "completed" \| "not_planned" }` | `200` |
| **Reopen Issue** | `PATCH /repos/{owner}/{repo}/issues/{number}` | `{ "state": "open" }` | `200` |
| **Close / Reopen PR** | `PATCH /repos/{owner}/{repo}/pulls/{number}` | `{ "state": "closed" \| "open" }` | `200` |
| **Merge PR** | `PUT /repos/{owner}/{repo}/pulls/{number}/merge` | `{ "merge_method": "merge" \| "squash" \| "rebase", "sha": "<head commit confirmed in the sheet>" }`. Options come from GraphQL `repository { mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed viewerDefaultMergeMethod pullRequest(number:) { headRefOid } }` when the sheet opens. | `200` (`405` not mergeable or method disallowed; `409` head moved) |
| **Approve Workflows** | `POST /repos/{owner}/{repo}/actions/runs/{run_id}/approve` *(same-repo fallback: `POST /repos/{owner}/{repo}/actions/runs/{run_id}/rerun`)* | Empty body. Fetches current head `ACTION_REQUIRED` workflow run IDs via GraphQL `PullRequestPendingWorkflows` (`isCrossRepository`, `checkSuites`), approves each fork run via `/approve`, and falls back to `/rerun` on `403` for same-repo PRs (e.g. Copilot coding agent). | `201` |
| **Submit PR Review** | `POST /repos/{owner}/{repo}/pulls/{number}/reviews` | `{ "event": "APPROVE" \| "REQUEST_CHANGES" \| "COMMENT", "body": "<markdown>" }` (`body` required for `REQUEST_CHANGES` and `COMMENT`) | `200` |
| **Mark Notification Done** | `DELETE /notifications/threads/{thread_id}` | Empty body | `204` |
| **Assign Issue to Copilot** | `POST /repos/{owner}/{repo}/issues/{number}/assignees` | `{ "assignees": ["copilot-swe-agent[bot]"], "agent_assignment": { "target_repo": "owner/repo", "base_branch": "<branch>", "custom_instructions": "...", "custom_agent": "...", "model": "..." } }` *(omit empty optional fields)* | `201` |
| **Start Standalone Copilot Task** | `POST /agents/repos/{owner}/{repo}/tasks` | `{ "prompt": "...", "base_ref": "<branch>", "model": "...", "custom_agent": "...", "create_pull_request": true }` *(omit nil/empty optional fields)* | `201` / `202` |

*Note on local actions:* **Snooze** and **Skip** never hit `GitHubAPI`; they are handled entirely by `Storage` (`user-state.sqlite`) and in-memory session state.

---

## 5. Pagination, Rate Limits, Retries & Cancellation

### 5.1 Pagination Guardrails
- **REST (`Link` header):** Parse RFC 8288 `<url>; rel="next"`. Cap at **`maxPages = 5`** (up to 250–500 items per source) per sync cycle. If a `next` link still exists when the cap is hit, return `isTruncated = true` so `Storage` skips destructive orphan pruning.
- **GraphQL (Cursors):** Discovery fetches `first: 100` per search (`discoveryPageSize`), since identity fields cost about the same at any page size. Follow `pageInfo.hasNextPage` cursors up to **`maxGraphQLPages = 5`** per search; `namespaceItems` is capped at **`maxNamespacePages = 2`** (its pages run sequentially, and those items are low-priority filler). If a search still has more pages, mark that slice `isTruncated = true` so its cached membership isn't pruned.

### 5.2 Rate-Limit Tracking & Cooldown Gate (`RateLimitTracker` Actor)
- Parse on every REST response: `X-RateLimit-Resource`, `X-RateLimit-Limit`, `X-RateLimit-Remaining`, `X-RateLimit-Reset`, and `Retry-After` (delta-seconds or HTTP-date).
- Parse on every GraphQL response: `data.rateLimit.{cost, remaining, resetAt}` (and fall back to HTTP `X-RateLimit-Reset` / `Retry-After` headers on GraphQL `RATE_LIMITED` errors).
- **Cooldown short-circuiting:**
  - On `403` / `429` rate limits (primary `X-RateLimit-Remaining: 0` or secondary `Retry-After` / secondary message) or GraphQL `RATE_LIMITED` errors, record an active cooldown in `RateLimitTracker` until `resetAt` (or a `60 s` fallback when omitted), return `.rateLimited(resource, resetAt, isSecondary)`, and **do not retry**.
  - Before sending any authenticated REST, GraphQL, or Event Streams request, `GitHubRequestExecutor` infers the target resource pool (`graphql`, `search`, or `core`) and short-circuits with `.rateLimited` (without hitting the network) while that pool's cooldown is active. Other pools remain unaffected.

### 5.3 Retry & Cancellation Policy
- **Read requests (`GET` & GraphQL queries):**
  - Up to **2 retries** with jittered exponential delays (`[0.5 s, 1.5 s] × (1 + 0..50% jitter)`) strictly for transient failures: HTTP `502`, `503` (honoring `Retry-After` up to `30 s`, or failing fast when `Retry-After > 30 s`), `504`, or transient `URLError` codes (`.timedOut`, `.cannotFindHost`, `.cannotConnectToHost`, `.networkConnectionLost`, `.dnsLookupFailed`, `.resourceUnavailable`), preserving the `URLError.errorCode` on failure.
  - Never retry `400`, `401`, `403`, `404`, `422`, `429`, non-transient `URLError`s (e.g. TLS/certificate errors, `.notConnectedToInternet`, `.badURL`), or `CancellationError`.
- **Dedicated `.ephemeral` `URLSession`:** Both standard REST/GraphQL (`20 s` request timeout / `60 s` resource timeout) and streaming transports disable `URLCache` and cookies (`reloadIgnoringLocalCacheData`, `httpShouldSetCookies = false`) so manual `ETag`/`304` handling and auth isolation are never interfered with by `URLSession.shared`.
- **Write requests (`POST`/`PATCH` mutations):** **0 automatic retries.** Surface the error cleanly so the user can retry explicitly with preserved input.
- **Structured Concurrency Cancellation:** Switching workspaces cancels the previous workspace's `Task` immediately; `GitHubRequestExecutor` propagates Swift task cancellation straight to `URLSession` and maps cancellation (including `URLError.cancelled`) to `CancellationError` (never logged as an API error in the sidebar).

### 5.4 Measured GraphQL Costs (Baseline)

Measured with `macos/scripts/bench-graphql.sh` (read-only; uses the GitHub CLI's token) against a large organization: 116 open PRs and 61 issues discovered for the viewer, 3 runs per row, one request at a time. **Cold** is the first request for a set of nodes; **warm** is the median of the repeats (GitHub caches computed fields for a while). Rerun with `./macos/scripts/bench-graphql.sh --scope org:<name> --runs 3`.

| Selection | Nodes | Cold ms | Warm ms | Notes |
| :--- | ---: | ---: | ---: | :--- |
| Discovery search, identity fields only (T0) | ≤ 100 | 1,750–4,650 | 1,800–2,900 | Flat in page size; returned 33–78 nodes per search |
| Pre-redesign work search (full PR selection) | 10 | 4,100–5,500 | 4,800–6,500 | One request hung for over an hour (the app's 20 s request timeout covers this) |
| Pre-redesign work search (issues / mentions) | 10 | 3,100–3,250 | 2,000–2,100 | |
| Pre-redesign full PR selection via `nodes(ids:)` | 25 | 11,315 | 9,260 | HTTP `504` on one run |
| PR `reviewDecision` | 25 | 2,976 | 2,183 | Most expensive content field (~80–120 ms/PR) |
| PR latest activity (`comments` / `reviews` / `commits(last: 1)`) | 25 | 2,001 | 1,780 | |
| PR title, URL, author, labels | 25 | 704 | 640 | |
| PR `additions` / `deletions` | 25 | 540 | 547 | |
| PR `reviewRequests` | 25 | 915–1,077 | 1,017–1,172 | |
| PR owner health (rollup state + `checkRunCountsByState`, check suites, `mergeable`, `reviewThreads`) | 25 | 2,522 | 1,982 | Aggregate counts replace `contexts(first: 50)` |
| PR reviewer health (rollup state + check suites) | 25 | 1,864 | 2,236 | |
| PR `mergeStateStatus` | 5 / 10 / 25 | 797 / 4,156 / 10,644 | 2,845 / 4,918 / 9,538 | ~430 ms per PR; HTTP `502` at 25 |
| PR `viewerPermission` + Projects Status | 25 | 827 | 822 | |
| Issue content (title, labels, type, blockers, parent, latest comment) | 25 | 781 | 768 | Issues are cheap at any batch size |
| Pre-redesign full Issue selection (7-level parent chain) | 25 | 1,252 | 1,165 | The inline parent chain is not expensive |

Every request costs 1–2 GraphQL points, so **latency, not the points budget, is the constraint**. A request has roughly 500 ms of fixed overhead plus a per-node cost (`ms ≈ 500 + perNode × n`), so batching small selections is cheap and batching expensive ones is not.

#### `updatedAt` Behavior

Measured with `macos/scripts/bench-updated-at.sh` (writes to a sandbox repository you own; cleans up afterwards). Bumps can arrive more than 4 s after the change, so the script waits 15 s before re-reading.

| Change | `updatedAt` advances? |
| :--- | :---: |
| Label added (issue or PR) | Yes |
| Comment added | Yes |
| PR review comment added (new review thread) | Yes |
| New commit on the PR's head branch | Yes |
| Blocked-by dependency added, or the blocking issue closed | **No** |
| Parent / sub-issue link added (child or parent) | **No** |
| Commit status posted on the head commit (CI result) | **No** |
| Review thread resolved | **No** |
| Base branch advanced (mergeability may change) | **No** |

Not yet covered (needs extra setup): Projects (v2) Status moves, issue type changes, review requests, and review approvals.

### 5.5 Measured Sync Budgets

Measured with `macos/scripts/bench-sync.sh --scope org:<name> --runs 4` (read-only). It runs the app's real `WorkspaceCoordinator` and `GitHubSyncClient` over URLSession with in-memory caches: one cold start, then background syncs with nothing changed. `--verbose` lists every GraphQL request. The test it runs is skipped unless the script provides a token, so CI never calls GitHub.

Results against a large organization (410 ranked tasks; searches returned 33–79 nodes each):

| Metric | Measured | Budget ([fetch redesign §2](./github-fetch-redesign.md#2-goals--budgets)) |
| :--- | ---: | :--- |
| Cold start to first ranked card | 4.1–4.6 s | ≤ 4 s — just over |
| Cold sync, everything hydrated | 18–22 s (37–42 GraphQL requests) | — |
| Steady-state sync wall time | 3.6–3.9 s median | ≤ 2 s — not met: the floor is the slowest concurrent search (`mentions:@me`, 2.4–3.9 s) |
| Steady-state work GraphQL requests per sync | 5 (organization) | ≤ 6 ✅ |
| Largest single GraphQL request | 3.1–3.9 s; one of three runs had a 7.2 s discovery search | ≤ 4 s, ceiling 6 s — met except for that search |
| `502`/`504` timeouts | 0 | 0 ✅ |
| Focused card | 1 request (+ avatars) | 1 ✅ |

---

## 6. Error Taxonomy (`GitHubAPIError`)

All HTTP, GraphQL, and transport failures normalize into a single actionable enum:

```swift
package enum GitHubAPIError: Error, Equatable, Sendable {
    /// HTTP 401 — token expired, revoked, or malformed
    case unauthorized(message: String)
    /// HTTP 403 with X-GitHub-SSO header or GraphQL FORBIDDEN SAML message
    case ssoRequired(organization: String?, authorizationURL: URL?)
    /// HTTP 403/429 primary or secondary rate limit
    case rateLimited(resource: String, resetAt: Date?, isSecondary: Bool)
    /// HTTP 403 missing scope or repo permission
    case forbidden(message: String, missingScope: String?)
    /// HTTP 404 resource deleted, private without access, or preview API unavailable
    case notFound(path: String)
    /// HTTP 422 validation error (e.g., PR already closed, missing review body)
    case validationFailed(message: String, details: [String])
    /// HTTP 5xx GitHub outage or gateway error
    case serverError(statusCode: Int, message: String?)
    /// Partial or fatal GraphQL `errors[]` array
    case graphQLErrors([GraphQLErrorItem])
    /// Offline, DNS, TLS, or timeout
    case network(code: Int, message: String)
    /// Unexpected API payload shape
    case decoding(endpoint: String, message: String)
}
```

### SAML SSO Detection
GitHub signals SAML SSO authorization requirements in two ways that `GitHubRequestExecutor` inspects automatically:
1. **REST:** `403` response containing `X-GitHub-SSO: required; url=https://github.com/orgs/.../sso?...` — parse the authorization URL so the UI can offer a direct click-through to authorize the token for that org.
2. **GraphQL:** Response contains `errors[]` with `type == "FORBIDDEN"` and message mentioning SAML SSO, potentially alongside partial `data` — return **both** the valid partial data and an `.ssoRequired` warning so non-SSO repos still render! An alias that comes back `null` or missing is reported as truncated (`isTruncatedBySource[key] == true`), so storage keeps its previously cached slice instead of pruning it.

---

## 7. Swift Protocol Boundaries (`GitHubAPI` Package Surface)

```swift
package protocol GitHubAuthProviding: Sendable {
    func requestDeviceCode() async throws -> DeviceCodeChallenge
    func pollForAccessToken(deviceCode: String, interval: TimeInterval) async throws -> OAuthTokenResult
    func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUser
    func fetchOrganizations() async throws -> [WorkspaceSummary]
}

package protocol GitHubSyncProviding: Sendable {
    func discoverWork(scope: WorkspaceScope, currentUserLogin: String) async throws -> WorkDiscovery
    func hydrateWork(_ requests: [WorkHydrationRequest], currentUserLogin: String, onBatch: @escaping @Sendable (WorkHydrationBatch) async -> Void) async throws -> WorkHydrationResult
    func fetchNotifications(validator: HTTPValidator?) async throws -> ConditionalResponse<[NormalizedNotification]>
    func fetchCopilotTasks(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<[NormalizedCopilotTask]>
    func fetchFocusedTask(_ task: TaskItem, currentUserLogin: String, includeComments: Bool) async throws -> FocusedTaskEnrichment
    func fetchRepoCopilotCapability(owner: String, repo: String) async throws -> RepoCapability
    func fetchWorkspaceRepositories(scope: WorkspaceScope, validator: HTTPValidator?) async throws -> ConditionalResponse<[RepositorySummary]>
    func fetchRepoBranches(owner: String, repo: String, validator: HTTPValidator?) async throws -> ConditionalResponse<[String]>
}

package protocol GitHubActionProviding: Sendable {
    func postComment(owner: String, repo: String, number: Int, body: String) async throws -> CreatedComment
    func updateIssueState(owner: String, repo: String, number: Int, state: IssueState, reason: IssueStateReason?) async throws
    func updatePullRequestState(owner: String, repo: String, number: Int, state: PRState) async throws
    func mergePullRequest(owner: String, repo: String, number: Int, method: MergeMethod, expectedHeadSHA: String) async throws
    func submitPullRequestReview(owner: String, repo: String, number: Int, event: ReviewEvent, body: String?) async throws
    func markNotificationDone(threadID: String) async throws
    func assignIssueToCopilot(owner: String, repo: String, number: Int, assignment: CopilotIssueAssignment) async throws
    func startCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest) async throws -> NormalizedCopilotTask
}
```

`ReviewEvent`, `IssueStateReason`, `CopilotIssueAssignment`, and `StartCopilotTaskRequest` are `Domain` types, so `UI`, `AppCore`, and `GitHubAPI` share one definition and UI intents pass them straight through to AppCore. Only `GitHubActionClient` knows their wire encodings (`apiValue`, e.g. `"REQUEST_CHANGES"`, `"not_planned"`).

### Activity Log Trace Hook
`GitHubRequestExecutor` accepts a lightweight `traceHandler: @Sendable (APITraceEvent) async -> Void` so `AppCore` forwards every request to `ActivityLogStore` without `GitHubAPI` depending on `Storage`. Tokens are never included in `APITraceEvent`. Successful GraphQL responses also carry `detail` (returned node count and query cost, e.g. `10 nodes, cost 1`), which the Activity Log appends to the operation name next to its duration, so each request profile's size and latency can be compared in the app.

---

## 8. Test Strategy (`GitHubAPITests`)

All tests inject a deterministic `MockHTTPTransport` with sanitized JSON fixtures (zero live network calls):

1. **OAuth Device Flow tests:** Normal approval, `authorization_pending` → `slow_down` interval increment → success, `expired_token`, and `access_denied`.
2. **GraphQL work searches & mapping:** Verify every search decodes cleanly, one failed search degrades to a partial warning, direct vs. team review requests map distinctly, bot authors set `isAuthorBot == true`, `mergeable == UNKNOWN` maps to `.unknown`, and GraphQL `errors[]` alongside partial `data` yields partial results instead of dropping valid items.
3. **Conditional REST caching (`ETag` & `If-Modified-Since`):** Verify headers are sent when validator exists, `304 Not Modified` returns `.notModified` cleanly without attempting JSON decode, and `X-Poll-Interval` is parsed.
4. **Pagination & truncation:** Verify RFC 8288 `Link` header parsing across multiple pages and verify `isTruncated == true` when `maxPages` cap is reached.
5. **Rate-limit & SAML SSO mapping:** Verify `403` with `X-RateLimit-Remaining: 0`, `429` with `Retry-After`, and `X-GitHub-SSO: required; url=...` map to exact `GitHubAPIError` cases.
6. **Copilot cloud agent endpoints & delegation metadata:** Verify `GET /agents/tasks` state mapping, `suggestedActors` capability detection (`copilot-swe-agent` present vs. absent), `HEAD:.github/agents` custom agent filename stripping (`.agent.md` → slug), conditional branch & workspace repository listing, `POST .../assignees` & `POST /agents/repos/{owner}/{repo}/tasks` payload serialization (omitting `model` when `Auto` and omitting blank optional fields), and graceful `403`/`404` handling.
7. **Retry & mutation safety:** Verify `GET` retries up to 2 times on `503` and succeeds on attempt 3; verify `POST` comment / review / Copilot task makes **strictly 1 attempt** on `503` (zero duplicate writes).
8. **Trace safety:** Assert `APITraceEvent` contains operation/path, status, latency, and rate-limit info, and **never** contains the bearer token.

---

## 9. Open Questions & Change Log

### Open Questions to Revisit During Implementation
- **GitHub App vs. OAuth App for Device Flow:** Decide whether to register Right Meow as a **GitHub App** (supports fine-grained permissions and cleaner enterprise org approval, plus user-to-server tokens compatible with `/agents/tasks`) or a classic **OAuth App** (simpler initial setup with `repo notifications read:org` scopes). *Recommendation: prefer a GitHub App if fine-grained org compatibility is a priority, or support OAuth App first with clear upgrade path—both use the identical OAuth Device Flow endpoints.*
- **Copilot Cloud Agent Public Preview Stability:** Because `/agents/tasks` and `agent_assignment` are in public preview, isolate their DTOs and leniently decode unknown future `state` values (e.g., `.unknown(rawValue)`) so API additions never crash decoding.
- **GraphQL Query Cost Monitoring:** Measure real GraphQL `rateLimit.cost` across large orgs during dogfooding; if `reviewThreads(first: 20)` inflates cost significantly, move unresolved thread counts to the lazy `FocusedPRDetailQuery`.

### Change Log
- **v1.2 (2026-12-08):** Added GitHub Event Streams (`GitHubEventStreamClient`, `HTTPStreamingTransport`, WHATWG `SSEFrameParser`) for live pull request SSE subscriptions (`POST/GET/DELETE /event-subscriptions`, `GET /event-subscriptions/{id}/events`) and targeted single-PR GraphQL refetch (`GitHubSyncClient.fetchPullRequest`).
- **v1.1 (2026-12-06):** Specified data sources for Copilot delegation pickers: `HEAD:.github/agents` custom-agent discovery in `RepoCopilotCapability`, conditional `GET` workspace repository & branch listing, `custom_agent` support on standalone tasks, and `Auto`-default model picker semantics.
- **v1 (2026-12-06):** Initial living specification covering `GitHubAPI` module architecture, OAuth Device Flow, batched GraphQL work discovery, conditional REST notifications, Copilot cloud agent endpoints, all v1 write actions, pagination/rate-limit/retry rules, SAML SSO handling, typed errors, and mock-transport test strategy.
