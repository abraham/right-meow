# Storage — Living Specification

> **Status:** Living Spec · v1 (Baseline)
> **Scope:** `Storage` boundary (local databases, HTTP validator cache, artifact blobs, Keychain, & OS I/O)
> **Related:** [architecture.md](./architecture.md) · [design.md](./design.md) · [prioritization-engine.md](./prioritization-engine.md)

---

## 1. Purpose & Design Goals

Right Meow feels instant because every workspace view, ranking pass, and activity log render reads from a fast local store while GitHub synchronization runs asynchronously in the background.

### Goals
1. **Instant-first UX (Stale-While-Revalidate):** Launch and switch workspaces in `< 10 ms` by serving cached tasks (`AsyncState.success(cachedTasks, metadata: LoadMetadata(isRefreshing: true, ...))`) while live GitHub requests validate in parallel.
2. **GitHub rate-limit stewardship:** Persist HTTP conditional validators (`ETag`, `Last-Modified`, and `X-Poll-Interval`) so unchanged endpoints return `304 Not Modified` at **zero** primary rate-limit cost.
3. **Clean separation of durable vs. evictable data:** Keep user-owned state (snoozes, preferences, activity log) separate from rebuildable GitHub API cache and large artifacts so clearing or recovering the cache never loses user state.
4. **Per-source isolation & partial-failure resilience:** Store each GitHub source slice independently so a rate-limited or SSO-blocked source keeps its last-known-good snapshot (with explicit staleness metadata) while healthy sources update freely.
5. **Zero ghost tasks:** Atomic per-source replacement + orphan garbage collection guarantees closed, merged, or reassigned items disappear promptly after a complete sync.
6. **Strict security & domain boundaries:** Tokens live exclusively in macOS Keychain; `ActivityLogStore` enforces token redaction before writing; `Domain` has zero persistence imports.

### Non-Goals (v1)
- Full offline mutation queue (in-app GitHub writes require live connectivity and surface recoverable errors with preserved drafts per [design.md](./design.md)).
- Cross-device iCloud sync of cached GitHub data or OAuth tokens.
- Full-text search index over entire repository histories.

---

## 2. Storage Topology & Technology Choices

### Recommended Engine: SQLite via GRDB.swift (WAL Mode)
For v1, **SQLite (GRDB.swift)** is preferred over SwiftData/CoreData:
- Explicit, testable SQL schema migrations and atomic multi-table transactions.
- WAL (`journal_mode = WAL`) enables lock-free concurrent UI reads while background sync writes.
- Native Swift 6 concurrency compatibility (`DatabasePool` / actor boundaries) without `@MainActor` thread-confinement friction.
- Fast `:memory:` database instances for deterministic unit and integration tests.

### macOS Storage & System I/O Layout

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  1. macOS Keychain (Secrets — Non-Synced)                                  │
│     • OAuth access token, granted scopes, authenticated login, expiry      │
│     • Accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly      │
├────────────────────────────────────────────────────────────────────────────┤
│  2. Durable User State (~/Library/Application Support/RightMeow/)          │
│     • user-state.sqlite (WAL, chmod 0600)                                  │
│     • Local snoozes, bounded redacted activity log,                        │
│       local-only ranking diagnostics                                       │
├────────────────────────────────────────────────────────────────────────────┤
│  3. User Preferences (~/Library/Preferences/com.abraham.right-meow.plist)  │
│     • Suite-isolated UserDefaults behind PreferencesStore                  │
│     • RankingPolicy preset/toggles, refresh interval, last workspace,      │
│       sidebar state, motion preference, AI consent & org privacy allowlist │
├────────────────────────────────────────────────────────────────────────────┤
│  4. Rebuildable GitHub Cache & Artifacts (~/Library/Caches/RightMeow/)     │
│     • github-cache.sqlite (WAL, chmod 0600)                                │
│       HTTP validators, workspaces, canonical entities, source slices,      │
│       per-source sync state, repo Copilot capability cache                 │
│     • blobs/ (content-addressed SHA-256 files, LRU-capped at 50 MB)        │
│       Large Markdown bodies, PR diff summaries, avatars                    │
├────────────────────────────────────────────────────────────────────────────┤
│  5. OS / System I/O Adapters & Ephemeral Session State                     │
│     • URLOpening (NSWorkspace, https-only allowlist) & ClipboardCopying    │
│     • In-memory session-skipped task IDs, active drafts, in-flight locks   │
└────────────────────────────────────────────────────────────────────────────┘
```

*Why split `Application Support` vs. `Caches`?*
macOS automatically excludes `~/Library/Caches/` from Time Machine backups and allows safe eviction/rebuild on schema corruption or "Clear Cache" without touching the user's snoozed tasks, activity history, or preferences.

---

## 3. Schema Design

### 3.1 Rebuildable GitHub Cache (`github-cache.sqlite`)

#### `http_validators` — Conditional Request & Poll Throttle Metadata
Powers `If-None-Match` (`ETag`), `If-Modified-Since` (`Last-Modified`), and GitHub's `X-Poll-Interval` header.

```sql
CREATE TABLE http_validators (
    cache_key             TEXT PRIMARY KEY,  -- e.g. "scope:acme-org|source:notifications|page:1"
    scope_key             TEXT NOT NULL,     -- "personal:<login>" or "org:<login>" or "global"
    source_kind           TEXT NOT NULL,     -- "notifications", "assigned_issues", "authored_prs", ...
    request_fingerprint   TEXT NOT NULL,     -- normalized URL + query + GraphQL variables hash
    etag                  TEXT,
    last_modified         TEXT,
    poll_interval_seconds INTEGER,           -- from X-Poll-Interval (e.g. 60)
    fetched_at            REAL NOT NULL,     -- Unix epoch seconds
    next_eligible_at      REAL NOT NULL,     -- fetched_at + max(soft_ttl, poll_interval)
    rate_limit_remaining  INTEGER,
    rate_limit_reset_at   REAL
);
CREATE INDEX idx_http_validators_scope ON http_validators(scope_key, source_kind);
```

#### `workspaces` — Personal & Organization Header List

```sql
CREATE TABLE workspaces (
    scope_key       TEXT PRIMARY KEY,        -- "personal:<login>" or "org:<login>"
    kind            TEXT NOT NULL,           -- "personal" | "organization"
    login           TEXT NOT NULL,
    display_name    TEXT,
    avatar_blob_key TEXT,
    sso_status      TEXT NOT NULL DEFAULT 'ok', -- "ok" | "sso_required" | "forbidden"
    last_synced_at  REAL
);
```

#### `cached_source_entities` — Per-Source Normalized GitHub Items
One row per `(scope_key, source_kind, canonical_id)` slice. Holds notification and Copilot-task observations; issue/PR work searches write the [node tables](#nodes-node_memberships-node_ancestors--normalized-issuepr-cache-fetch-redesign) instead. Storing each source slice independently prevents concurrent syncs (`GraphQL`, `/notifications`, `/agents/tasks`) from clobbering one another's fields in SQLite and makes `Domain.TaskDeduplicator` the single, commutative merge engine on read (and for intra-slice deduplication on write). Replacing a complete source slice automatically clears stale per-source fields (`copilot_state`, `notification_thread_id`) and removes orphaned items with zero ghost tasks.

```sql
CREATE TABLE cached_source_entities (
    scope_key                      TEXT NOT NULL,     -- "personal:<login>" or "org:<login>"
    source_kind                    TEXT NOT NULL,     -- SourceKind raw value ("authored_pr", "notifications", "copilot_tasks", ...)
    canonical_id                   TEXT NOT NULL,     -- "pr:owner/repo#418" | "issue:owner/repo#884" | "copilot:<task_id>" | "notif:<thread_id>"
    account_login                  TEXT NOT NULL,
    repo_owner                     TEXT NOT NULL,
    repo_name                      TEXT NOT NULL,
    kind                           TEXT NOT NULL,     -- "pullRequest" | "issue" | "copilotSession" | "notificationOnly"
    number                         INTEGER,
    title                          TEXT NOT NULL,
    url                            TEXT NOT NULL,
    author_login                   TEXT NOT NULL,
    author_avatar_url              TEXT,
    is_author_bot                  INTEGER NOT NULL DEFAULT 0,
    sources_json                   TEXT NOT NULL,     -- JSON array of TaskSource values contributed by this slice
    is_open                        INTEGER NOT NULL DEFAULT 1,
    updated_at                     REAL NOT NULL,
    last_human_activity_at         REAL,
    last_activity_by_current_user  INTEGER NOT NULL DEFAULT 0,
    pr_health_json                 TEXT,              -- serialized PRHealth with SignalAvailability
    issue_metadata_json            TEXT,              -- serialized IssueMetadata (labels, issueType, ancestorIssueIDs, openBlockerCount)
    workflow_json                  TEXT,              -- serialized WorkflowMetadata (labels, projectStatuses) for issues & PRs
    copilot_state                  TEXT,              -- queued | in_progress | waiting_for_user | completed | failed | ...
    linked_pr_number               INTEGER,
    linked_issue_number            INTEGER,
    notification_thread_id         TEXT,
    fetched_at                     REAL NOT NULL,
    PRIMARY KEY (scope_key, source_kind, canonical_id)
);
CREATE INDEX idx_source_entities_scope_owner ON cached_source_entities(scope_key, repo_owner COLLATE NOCASE);
CREATE INDEX idx_source_entities_canonical ON cached_source_entities(canonical_id);
CREATE INDEX idx_source_entities_repo_num ON cached_source_entities(repo_owner COLLATE NOCASE, repo_name COLLATE NOCASE, number);
```

#### `nodes`, `node_memberships`, `node_ancestors` — Normalized Issue/PR Cache (Fetch Redesign)
Introduced by migration `v7_normalized_nodes` for the [fetch redesign](./github-fetch-redesign.md#8-storage-changes) and written through `NodeCacheStore` (`applyDiscovery`, `upsertNodes`, `nodeFetchStates`). Work searches write only these tables: migration `v8_work_searches_to_nodes` deleted their old `cached_source_entities` rows (so the first launch after upgrading syncs from scratch), and a complete `applyDiscovery` also clears any legacy rows left for that slice.

- **One row per issue/PR**, keyed by `canonical_id` (with GitHub's GraphQL `node_id` unique, so a transferred or renamed item replaces its old row). Columns are grouped by `FieldTier` (identity, content, volatile, slow metadata) with a fetched-at time per tier, so hydrating one tier never overwrites another tier's cached fields. `content_updated_at` records the `updatedAt` the content was fetched at; `NodeFetchState.needsContent` is true once discovery sees a newer `updatedAt`. `SignalAvailability` values are stored as the known value's raw string or `?reason`; tiers never fetched read back as `.unknown(reason: "not_fetched")`.
- **Write-through patches** (close/reopen, review, workflow approval, comment, targeted PR refetch) update the matching `nodes` row as well as any `cached_source_entities` slices.
- **`node_memberships`** records which slice (`scope_key`, `source_kind`) found each node and that slice's `TaskSource`s (e.g. team review slugs). `applyDiscovery` replaces a slice's memberships atomically, or only adds members when the page set is truncated, then deletes nodes left in no slice (memberships cascade).
- **`node_ancestors`** stores the epic parent chain as `child → parent` links (written with the slow-metadata tier), recomposed into `IssueMetadata.ancestorIssueIDs` (up to 7 levels) on read. Links are kept while reachable from a node.
- **Read path:** `loadWorkspaceSnapshot` composes `TaskItem`s from hydrated nodes (content tier fetched) with the union of their memberships' sources, then deduplicates them together with `cached_source_entities` rows through `Domain.TaskDeduplicator`, so notifications and Copilot sessions still merge onto the same PR or issue.

```sql
CREATE TABLE nodes (
    canonical_id TEXT PRIMARY KEY, node_id TEXT UNIQUE, account_login TEXT NOT NULL,
    -- identity
    repo_owner TEXT NOT NULL, repo_name TEXT NOT NULL, kind TEXT NOT NULL, number INTEGER,
    is_open INTEGER NOT NULL DEFAULT 1, is_draft INTEGER NOT NULL DEFAULT 0, updated_at REAL NOT NULL,
    identity_fetched_at REAL NOT NULL,
    -- content
    title TEXT, url TEXT, author_login TEXT, author_avatar_url TEXT, is_author_bot INTEGER NOT NULL DEFAULT 0,
    last_human_activity_at REAL, last_activity_by_current_user INTEGER NOT NULL DEFAULT 0, labels_json TEXT,
    review_decision TEXT, additions INTEGER, deletions INTEGER, issue_type TEXT,
    content_updated_at REAL, content_fetched_at REAL,
    -- volatile
    checks_state TEXT, checks_failing_count INTEGER, mergeable_state TEXT, unresolved_threads TEXT,
    workflows_awaiting_approval INTEGER NOT NULL DEFAULT 0, open_blocker_count INTEGER NOT NULL DEFAULT 0,
    volatile_fetched_at REAL,
    -- slow metadata
    project_statuses_json TEXT, slow_metadata_fetched_at REAL
);
CREATE TABLE node_memberships (
    scope_key TEXT NOT NULL, source_kind TEXT NOT NULL,
    canonical_id TEXT NOT NULL REFERENCES nodes(canonical_id) ON DELETE CASCADE,
    sources_json TEXT NOT NULL, fetched_at REAL NOT NULL,
    PRIMARY KEY (scope_key, source_kind, canonical_id)
);
CREATE TABLE node_ancestors (
    child_canonical_id TEXT PRIMARY KEY, parent_canonical_id TEXT NOT NULL, fetched_at REAL NOT NULL
);
```

#### `source_sync_state` — Per-Source Health & Partial-Failure Tracking
Directly feeds `AsyncState.success(data, metadata)` partial warnings and the rate-limit / SSO warning banner in [design.md](./design.md).

```sql
CREATE TABLE source_sync_state (
    scope_key         TEXT NOT NULL,
    source_kind       TEXT NOT NULL,
    status            TEXT NOT NULL,         -- "ok" | "rate_limited" | "sso_required" | "permission_denied" | "error"
    last_attempt_at   REAL NOT NULL,
    last_success_at   REAL,
    next_retry_at     REAL,                  -- rate limit reset or backoff timestamp
    http_status       INTEGER,
    error_message     TEXT,                  -- user-safe, redacted summary
    pages_fetched     INTEGER NOT NULL DEFAULT 0,
    is_truncated      INTEGER NOT NULL DEFAULT 0, -- 1 if pagination stopped early (prevents destructive pruning)
    PRIMARY KEY (scope_key, source_kind)
);
```

#### `repo_capabilities` — Copilot Cloud Agent Availability, Custom Agents & Branches Cache
Caches GraphQL `suggestedActors(capabilities: [CAN_BE_ASSIGNED])`, discovered `.github/agents` slugs, default branch, and lazily fetched branch lists per repository so the "Delegate to Copilot" sheet renders instantaneously.

```sql
CREATE TABLE repo_capabilities (
    repo_full_name         TEXT PRIMARY KEY, -- lowercased "owner/repo"
    copilot_available      INTEGER NOT NULL, -- 0 or 1
    copilot_bot_global_id  TEXT,             -- GraphQL node ID for copilot-swe-agent
    default_branch         TEXT,
    custom_agents_json     TEXT,             -- JSON array of discovered `.github/agents` slugs
    branches_json          TEXT,             -- JSON array of branch names (lazily populated)
    branches_expires_at    REAL,             -- 15m TTL for branch dropdown refresh
    checked_at             REAL NOT NULL,
    expires_at             REAL NOT NULL     -- 24h TTL for capability + custom agents
);
```

Once `branches_expires_at` passes (even while the capability is still fresh), `ActionCoordinator.prepareCopilotDelegation` revalidates branches with the stored `ETag`. A `304` reuses `branches_json` (`loadRepoBranches` ignores expiry) and extends the TTL. A `304` with no stored list refetches without a validator.

#### `workspace_repos` — Cached Repository Picker Index
Caches recently pushed repositories per workspace (`Personal` or `Organization`) for the standalone Copilot task target-repository picker, merged with repositories already observed in `cached_entities`.

```sql
CREATE TABLE workspace_repos (
    repo_full_name  TEXT PRIMARY KEY,        -- lowercased "owner/repo"
    scope_key       TEXT NOT NULL,           -- "personal:<login>" or "org:<login>"
    default_branch  TEXT,
    is_private      INTEGER NOT NULL DEFAULT 0,
    pushed_at       REAL,
    fetched_at      REAL NOT NULL
);
CREATE INDEX idx_workspace_repos_scope ON workspace_repos(scope_key, pushed_at DESC);
```

#### `artifact_index` — Disk Blob Ledger (LRU-Managed)
Tracks large/optional GitHub artifacts stored on disk under `~/Library/Caches/RightMeow/blobs/<sha256>`.

```sql
CREATE TABLE artifact_index (
    blob_key          TEXT PRIMARY KEY,      -- SHA-256 hex digest
    artifact_kind     TEXT NOT NULL,         -- "markdown_body" | "comment_thread" | "pr_checks_detail" | "avatar"
    content_type      TEXT NOT NULL,         -- "text/markdown" | "application/json" | "image/png"
    byte_size         INTEGER NOT NULL,
    created_at        REAL NOT NULL,
    last_accessed_at  REAL NOT NULL,
    expires_at        REAL NOT NULL
);
CREATE INDEX idx_artifact_lru ON artifact_index(last_accessed_at ASC);
```

---

### 3.2 Durable User State (`user-state.sqlite`)

```sql
CREATE TABLE snoozed_tasks (
    canonical_id   TEXT PRIMARY KEY,
    scope_key      TEXT NOT NULL,
    task_title     TEXT NOT NULL,            -- cached for "Manage Snoozed Items" UI even if evicted from API cache
    snoozed_at     REAL NOT NULL,
    snoozed_until  REAL NOT NULL,
    woken_at       REAL                      -- set when surfaced after expiry for wake-bump window
);
CREATE INDEX idx_snoozed_scope ON snoozed_tasks(scope_key, snoozed_until);

CREATE TABLE activity_log (
    id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    timestamp          REAL NOT NULL,
    category           TEXT NOT NULL,        -- "api" | "action" | "ai" | "auth"
    summary            TEXT NOT NULL,        -- e.g. "GET /agents/tasks (2 sessions)"
    endpoint_or_action TEXT NOT NULL,
    http_status        INTEGER,
    duration_ms        INTEGER,
    outcome            TEXT NOT NULL,        -- "ok" | "warning" | "error"
    redacted_details   TEXT                  -- bounded JSON/text, guaranteed secret-free
    web_url            TEXT                  -- github.com page the entry is about (redacted like other fields); v2_activity_web_url
);
CREATE INDEX idx_activity_log_ts ON activity_log(timestamp DESC);

CREATE TABLE ranking_diagnostics (
    signal_id        TEXT PRIMARY KEY,
    shown_as_top     INTEGER NOT NULL DEFAULT 0,
    acted_count      INTEGER NOT NULL DEFAULT 0,
    skipped_count    INTEGER NOT NULL DEFAULT 0,
    snoozed_count    INTEGER NOT NULL DEFAULT 0,
    updated_at       REAL NOT NULL
);
```

### 3.3 User Preferences (`com.abraham.right-meow.plist`)

Lightweight, non-sensitive user preferences live in standard macOS `UserDefaults` (`~/Library/Preferences/com.abraham.right-meow.plist`, matching the Homebrew Cask `zap` entry in [ci-cd.md](./ci-cd.md)) behind a typed, actor-isolated `PreferencesStore` (using a dedicated suite name in tests so tests never mutate host preferences):

| Key | Swift Type | Default | Notes |
| :--- | :--- | :--- | :--- |
| `preferences.schema_version` | `Int` | `1` | Supports forward preference migrations. |
| `preferences.ranking_policy` | `RankingPolicy` (`Codable`) | `.balanced` | Preset + rule toggles from [prioritization-engine.md](./prioritization-engine.md). |
| `preferences.last_workspace_scope` | `WorkspaceScope?` (`Codable`) | `nil` (Personal) | Restores active header workspace on launch. |
| `preferences.auto_refresh_seconds` | `TimeInterval` | `60` | Clamped to `[30, 600]` seconds. |
| `preferences.sidebar_visible` | `Bool` | `false` | Restores Activity Log sidebar state. |
| `preferences.animations_enabled` | `Bool` | `true` | Always overridden when macOS Reduce Motion is enabled. |
| `preferences.ai_privacy` | `AIPrivacyPreferences` (`Codable`) | All tiers `off` | Independent Tier 1 / Tier 2 opt-ins, allowed orgs list, & private-repo toggle per [ai.md](./ai.md). |

*Security rule:* OAuth tokens, GitHub payloads, and private repository text are **never** stored in `UserDefaults`.

---

## 4. Caching, Validation & Consistency Semantics

### 4.1 Stale-While-Revalidate (SWR) Read Path
1. **Immediate Read:** When opening a workspace, `AppCore` reads hydrated `nodes` (with their memberships), `cached_source_entities`, and `source_sync_state`, merges them through `Domain.TaskDeduplicator`, and combines the result with `snoozed_tasks`.
   - If cached entities exist → rank immediately and emit `AsyncState.success(rankedTasks, metadata: LoadMetadata(isRefreshing: true, isFromCache: true, ...))`.
   - If cache is empty for this workspace → emit `AsyncState.loading`.
2. **Conditional Revalidation:** Issue/PR work is revalidated by discovery and tier TTLs instead (GraphQL has no `ETag`; see [core.md](./core.md) and the [fetch redesign](./github-fetch-redesign.md#6-hydration-planner--batched-fetcher)). For each REST source in the workspace:
   - Skip automatic background fetch if `now < http_validators.next_eligible_at` (unless the user clicked manual refresh `[↻]`, which still sends `ETag`/`If-Modified-Since` so GitHub can return a free `304`).
   - Attach `If-None-Match: <etag>` or `If-Modified-Since: <last_modified>` from `http_validators`.
3. **Response Handling:**
   - **`304 Not Modified`:** Update `http_validators.fetched_at`, `next_eligible_at`, and `source_sync_state.status = 'ok'` / `last_success_at = now`. Do **not** rewrite entity rows.
   - **`200 OK` (Complete Pagination):** Run an atomic SQLite write transaction:
     1. Deduplicate intra-slice items via `TaskDeduplicator`.
     2. Delete existing `cached_source_entities` rows for `(scope_key, source_kind)` (zero ghost tasks and zero stale per-source fields).
     3. Insert/replace this source slice's rows without touching any other `source_kind`.
     4. Update `http_validators` and `source_sync_state` (`is_truncated = 0`).
   - **`200 OK` (Truncated / Partial Pagination):** Upsert fetched items into `(scope_key, source_kind)` and record `is_truncated = 1`, without deleting unvisited rows so items on unfetched pages aren't falsely evicted.
   - **`403` / `429` (Rate Limit) or `403` (SAML SSO) or Network Error:** Preserve all existing cached rows for that source, record `source_sync_state` with `status`, `next_retry_at` (from `X-RateLimit-Reset` or `Retry-After`), and surface a partial-error warning in the UI.

### 4.2 Write-Through Mutation & Cache Invalidation
When an in-app GitHub action succeeds (`actionState: .submitting -> .succeeded`), update the local cache **immediately** in a single transaction so the UI advances with zero waiting:

| User Action | Immediate Local Cache Mutation | Validator Invalidation |
| :--- | :--- | :--- |
| **Mark Notification Read** | Delete matching `notifications` slice row from `cached_source_entities` and clear `notification_thread_id` on any remaining slices. | Clear `notifications` ETag for scope. |
| **Close Issue / PR** | Set `is_open = 0` on matching `cached_source_entities` slices (removes from open queue unless unread error remains). | Clear `assigned_issues` / `authored_prs` ETag. |
| **Reopen Issue / PR** | Set `is_open = 1`, touch `updated_at = now` on matching slices. | Clear `assigned_issues` / `authored_prs` ETag. |
| **Approve / Request Changes** | Delete matching `review_requested` slice row; patch `pr_health_json.reviewDecision` on any remaining slices for that PR. | Clear `review_requests` ETag. |
| **Comment on Issue / PR** | Set `last_activity_by_current_user = 1`, `updated_at = now`, append preview if cached. | Invalidate entity's `comment_thread` blob. |
| **Assign to Copilot / Start Task** | Upsert `copilot_task` source slice (`copilot_state = 'queued'`) and link to issue/PR. | Clear `copilot_tasks` ETag; shorten next poll TTL to 15s. |
| **Snooze (Local)** | Insert/update `snoozed_tasks` in `user-state.sqlite`. | None (local-only). |
| **Skip (Session)** | Insert `canonicalID` into in-memory `skippedIDs` set. | None (ephemeral). |

*Failure rule:* If a GitHub mutation fails, **zero** cache rows are modified and the user's draft text remains intact in UI state.

### 4.3 Recommended TTLs & Eviction Budgets

| Data Category | Soft TTL (Auto-Refresh) | Hard Expiration / Eviction | Notes |
| :--- | ---: | ---: | :--- |
| **Notifications** | `max(60s, X-Poll-Interval)` | 7 days unseen | Always send `If-Modified-Since`. |
| **Issues, PRs, & Reviews** | `60s` | Pruned on complete sync | Uses `ETag` per query/page. |
| **PR Health Enrichment (GraphQL)** | `45s` (15s for focused #1) | 24h stale marker | Batched GraphQL query for top-N open PRs. |
| **Copilot Agent Tasks** | `30s` (15s if `queued`/`in_progress`) | Pruned on complete sync | Surfaces `waiting_for_user` quickly. |
| **Repo Copilot Capability & Custom Agents** | `24h` | `7d` | Invalidated immediately on `403`/`422` assignment error. |
| **Repo Branches (Delegation Picker)** | `15m` | `24h` | Conditional `ETag`; fetched lazily on branch dropdown open. |
| **Workspace Repos (Delegation Picker)** | `1h` | Pruned on complete sync | Conditional `ETag`; merged with repos in `cached_entities`. |
| **Workspaces (Orgs list)** | `6h` | Pruned on complete sync | Refreshed immediately on manual refresh or auth change. |
| **Artifact Blobs (Disk)** | `7d` | **50 MB** LRU hard cap | Swept asynchronously on app launch & post-sync. |
| **Activity Log** | Durable | **500 rows** FIFO cap | Pruned inside the same insert transaction. |

---

## 5. Swift Protocol Boundaries (`Storage` Module)

`AppCore` and `GitHubAPI` interact with `Storage` exclusively through `Sendable` protocols—never raw SQL or Keychain APIs:

```swift
package protocol GitHubCacheStore: Sendable {
    func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot
    func applySourceSync(
        scope: WorkspaceScope,
        source: SourceKind,
        items: [NormalizedSourceItem],
        isTruncated: Bool,
        syncMeta: SourceSyncMetadata
    ) async throws
    func recordSourceNotModified(scope: WorkspaceScope, source: SourceKind, at: Date) async throws
    func recordSourceFailure(scope: WorkspaceScope, source: SourceKind, failure: SourceFailure) async throws
    func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws
    func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability?
    func saveRepoCapability(_ capability: RepoCapability) async throws
    func saveRepoBranches(repoFullName: String, branches: [String], expiresAt: Date) async throws
    func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary]
    func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary]) async throws
    func purgeAllCachedData() async throws
}

package protocol HTTPValidatorStore: Sendable {
    func validator(for cacheKey: String) async throws -> HTTPValidator?
    func upsert(_ validator: HTTPValidator) async throws
    func invalidate(scope: WorkspaceScope, source: SourceKind) async throws
    func purgeAll() async throws
}

package protocol ArtifactBlobStore: Sendable {
    func readBlob(key: String) async throws -> Data?
    func writeBlob(_ data: Data, kind: ArtifactKind, contentType: String, ttl: TimeInterval) async throws -> String
    func enforceSizeLimit(maxBytes: Int) async throws
    func purgeAll() async throws
}

package protocol UserStateStore: Sendable {
    func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask]
    func allActiveSnoozes(now: Date) async throws -> [SnoozedTask]
    func recentlyExpiredSnoozes(scope: WorkspaceScope, within window: TimeInterval, now: Date) async throws -> [SnoozedTask]
    func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date) async throws
    func unsnooze(canonicalID: TaskCanonicalID) async throws
    func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws
    func rankingDiagnostics() async throws -> [RankingDiagnosticRecord]
}

package protocol ActivityLogStore: Sendable {
    func append(_ entry: ActivityEntry) async // enforces redaction & 500-row cap
    func recentEntries(filter: ActivityFilter, limit: Int) async throws -> [ActivityEntry]
    func clearAll() async throws
}

package protocol TokenStore: Sendable {
    func loadSession() async throws -> AuthSession?
    func saveSession(_ session: AuthSession) async throws
    func clearSession() async throws
}

package protocol PreferencesStore: Sendable {
    func load() async -> AppPreferences
    func update(_ mutate: @Sendable (inout AppPreferences) -> Void) async -> AppPreferences
    func resetToDefaults() async
}

/// Thin OS/system I/O boundaries (backed by NSWorkspace / NSPasteboard in prod, spies in tests)
package protocol URLOpening: Sendable {
    /// Rejects non-https schemes (e.g. file://, javascript:) before invoking NSWorkspace
    func openExternalURL(_ url: URL) async throws
}

package protocol ClipboardCopying: Sendable {
    func copyString(_ value: String) async
}
```

### System I/O Safety Rules
- **`URLOpening` scheme allowlist:** Only `https://` URLs are passed to `NSWorkspace.shared.open(_:)`; any other scheme throws `SystemIOError.disallowedURLScheme` so untrusted GitHub payload links cannot trigger local `file://` or custom URL schemes.
- **`ClipboardCopying`:** Used for one-click Device Flow verification code copy (`[ Copy ]`) and redacted Activity Log export (`[ Copy ]`); never copies raw OAuth tokens.

---

## 6. Security, Privacy & Failure Recovery

1. **Mandatory Redaction in `ActivityLogStore`:** Before persisting any log entry, run a centralized redactor that strips/replaces `Authorization` headers, `Bearer ...`, `gho_`/`ghp_`/`ghu_`/`github_pat_` token prefixes, secret query/JSON params (`access_token`, `client_secret`, `password`, … in `key=value` and `"key":"value"` form), passwords in URLs (`https://user:[REDACTED]@host`), and cookie values with `[REDACTED]`.
2. **Account Isolation & Sign-Out Wipe:**
   - Store `account_login` on cached data; if the authenticated user changes, automatically run `purgeAllCachedData()`, `HTTPValidatorStore.purgeAll()`, and `ArtifactBlobStore.purgeAll()` before loading the new account.
   - Sign-out clears Keychain, wipes `~/Library/Caches/RightMeow/`, and optionally clears `activity_log` & `snoozed_tasks`. A failed purge or Keychain removal aborts the sign-out (or account switch) and is reported to the user rather than ignored.
3. **Filesystem Permissions:** Create database files and the `blobs/` directory with POSIX mode `0600` / `0700` (owner-only).
4. **Database Corruption Self-Healing:**
   - **`github-cache.sqlite`:** If SQLite fails integrity check or migration fails, delete the file + WAL/SHM sidecars + `blobs/`, recreate a fresh schema, log a warning to Activity Log, and trigger a clean full sync. The user sees a brief loading skeleton, never a crash. Environmental SQLite errors (`BUSY`, `LOCKED`, `IOERR`, `FULL`, `CANTOPEN`, `PERM`, `READONLY`, `NOMEM`, …) and non-SQLite errors are rethrown instead, because deleting the file wouldn't fix them and could wipe a healthy cache. They fall through to the unrecoverable-open path below.
   - **`user-state.sqlite`:** Run numbered, idempotent forward migrations inside transactions, copying a timestamped pre-migration backup (`user-state.bak`) before any schema upgrade.
   - **Unrecoverable open failure:** If a store still can't be opened (disk full, permissions, `user-state.sqlite` won't open), `AppDependencies.production()` throws `StorageStartupError` and the app shows a full-window recovery screen (`Try Again` · `Show in Finder` · `Quit`). It **never** falls back to in-memory stores, which would silently discard sign-in, snoozes, and history on the next launch.
5. **Atomic Blob Writes:** Write disk artifacts to a temp file in `blobs/` and atomically rename (`Data.write(to:options:.atomic)`) before inserting the `artifact_index` row so crashes never leave half-written files.

---

## 7. Performance Targets & Test Strategy

### Performance Budgets
- `loadWorkspaceSnapshot` (up to 500 entities): **`< 10 ms`**
- `applySourceSync` transaction (100 entities): **`< 15 ms`**
- `append` to `activity_log` (with 500-row cap prune): **`< 2 ms`**
- Total local footprint: `github-cache.sqlite` **`< 50 MB`**, `blobs/` **`<= 50 MB`**, `user-state.sqlite` **`< 5 MB`**.

### Required Test Suite (`StorageTests` using `:memory:` & Temp Dirs)
1. **Schema & migration tests:** Fresh install + step-by-step migration upgrades from v1 onward.
2. **Conditional HTTP cache lifecycle:** Store `ETag` → verify `304 Not Modified` updates timestamps without losing entities → verify manual invalidation clears validator.
3. **Per-source replacement & ghost-task cleanup:** Sync `assigned_issues` with `[#1, #2]`, then sync again with `[#2]` → `#1` is removed; if `#1` still has an active `mention` source slice, `#1` stays with only the `mention` slice.
4. **Truncated sync protection:** Verify `isTruncated == true` upserts fetched items without deleting older rows.
5. **Partial-failure preservation:** Simulate `403` rate-limit on `notifications` while `authored_prs` succeeds → cached notifications survive and `WorkspaceCacheSnapshot.partialErrors` reports the rate limit + reset time.
6. **Optimistic write-through patches:** Verify Mark Done, Close Issue, Approve PR, and Assign to Copilot update snapshots immediately and invalidate the matching validators.
7. **LRU blob eviction & orphan cleanup:** Exceed `maxBytes` cap and verify oldest-accessed blobs are deleted from both disk and `artifact_index`.
8. **Activity log bounds & secret redaction:** Insert 600 rows → assert exact count `500` (newest retained); pass raw `Bearer gho_secret123` → assert `[REDACTED]` in persisted row.
9. **Corruption recovery & account switch wipe:** Corrupt `github-cache.sqlite` bytes on disk → assert store self-heals cleanly without losing `user-state.sqlite` snoozes.
10. **Preferences & System I/O boundaries:** Verify `PreferencesStore` persists `RankingPolicy`, workspace scope, and `AIPrivacyPreferences` in an isolated test `UserDefaults` suite without mutating global defaults; verify `URLOpening` allows `https://` and rejects `file://` / `http://` / custom schemes; verify `ClipboardCopying` spy captures copied device codes and redacted logs.
11. **Normalized node cache (`NodeCacheTests`):** One node per item across slices; atomic membership replacement prunes nodes left in no slice while truncated slices keep members; tier-scoped writes leave other tiers untouched and unfetched tiers read as `.unknown("not_fetched")`; a newer discovered `updatedAt` marks content stale; parent chains round-trip; nodes merge with notification and Copilot observations for the same PR.

---

## 8. Open Questions & Change Log

### Open Questions to Revisit After Dogfooding
- Should we cache **GraphQL PR enrichment** separately for the single focused `#1` task (with deeper check run logs/review comments) vs. lightweight rollup fields for `#2..N`? *(Recommended: yes—store lightweight `PRHealth` in `cached_entities` and lazy-load full review comments into `artifact_index` only when an item reaches top-3.)*
- Should `activity_log` support optional JSON export from the sidebar for bug reports (already redacted)?
- When fast-follow AI providers (**Apple Foundation Models** / **Copilot SDK**) land, should AI annotations be cached in `github-cache.sqlite` keyed by `(canonical_id, entity_updated_at, provider_tier)` so unchanged tasks don't re-run inference? *(Strongly recommended—add an `ai_annotations` table in schema v2.)*

### Change Log
- **v1.2 (2026-12-06):** Extended `repo_capabilities` (`custom_agents_json`, `branches_json`, `branches_expires_at`), added `workspace_repos` table, TTLs, and `GitHubCacheStore` methods for Copilot delegation pickers.
- **v1.1 (2026-12-06):** Added `PreferencesStore` (`com.abraham.right-meow.plist` key schema & defaults) and OS/system I/O protocols (`URLOpening` with `https://`-only scheme enforcement, `ClipboardCopying`) plus corresponding test coverage.
- **v1 (2026-12-06):** Initial living specification defining the 3-store macOS topology (Keychain, `user-state.sqlite`, `github-cache.sqlite` + `blobs/`), GRDB/SQLite WAL schemas, HTTP `ETag`/`If-Modified-Since` conditional caching, per-source atomic replacement & ghost-task GC, write-through mutation rules, redaction/security guarantees, and test matrix.
