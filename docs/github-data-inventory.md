# GitHub Data Field Inventory — Living Specification

> **Status:** Living Spec (Field-Level Reference)
> **Scope:** Every GitHub API data field Right Meow reads: the request that returns it, the `Domain` property it maps to, the ranking signal or UI it drives, and where the same data is available across GitHub's REST and GraphQL APIs
> **Related:** [github-api.md](./github-api.md) · [github-fetch-redesign.md](./github-fetch-redesign.md) · [prioritization-engine.md](./prioritization-engine.md) · [design.md](./design.md) · [github-auth.md](./github-auth.md) · [storage.md](./storage.md)

---

## 1. Purpose & Conventions

[github-api.md](./github-api.md) describes *how* Right Meow talks to GitHub (endpoints, pagination, rate limits). This document is the field-level inventory: for each value read from a response, it answers:

1. **Where it comes from** — the exact request and field path Right Meow uses today.
2. **What it becomes** — the `Domain` property (`TaskItem`, `PRHealth`, `IssueMetadata`, `WorkflowMetadata`, …).
3. **What it drives** — ranking signals (by `RankingSignalID`), eligibility rules, deduplication, or UI.
4. **Where else it lives** — the equivalent field on the other API (REST ⇄ GraphQL), so a source can be swapped without guessing.

**Notation**

| Mark | Meaning |
| :--- | :--- |
| **Used today** column | The request and field path Right Meow sends now. GraphQL paths are relative to the selected node; REST paths are JSON keys. |
| **REST** / **GraphQL** column | The same data on the other API. *GraphQL only* / *REST only* means no equivalent exists. |
| Signal IDs (`pr.authored.ci_failing`) | Ranking signals from [prioritization-engine.md](./prioritization-engine.md); weights in §11. |
| `UI:` | Display-only use (Focus Card, sheets, pickers). |

All REST paths are relative to `https://api.github.com`. `{o}/{r}` is `{owner}/{repo}`; `{n}` is the issue or PR number.

---

## 2. Requests at a Glance

| Request | Client method | When | Returns |
| :--- | :--- | :--- | :--- |
| GraphQL `WorkspaceDiscovery` (one per search alias) | `GitHubSyncClient.discoverWork` | Every workspace sync | Identity fields + slice membership ([fetch redesign §5](./github-fetch-redesign.md#5-discovery-layer)) |
| GraphQL `WorkHydration` (`nodes(ids:)`) | `GitHubSyncClient.hydrateWork` | New/changed nodes and due tiers each sync; volatile-only scheduler ticks; Event Streams events | The fields below (§3, §4) for the tiers requested ([fetch redesign §6–§7](./github-fetch-redesign.md#6-hydration-planner--batched-fetcher)) |
| GraphQL `WorkspaceWorkSearch` (one per search alias) | `GitHubSyncClient.fetchWorkspaceWork` | Tests only (golden reference until the redesign cutover) | PR + Issue work items with every field (§3, §4) |
| GraphQL `PullRequestMergeStates` | `GitHubSyncClient` (after each hydration batch with PR volatile fields) | Only for "Ready to merge" candidates | `mergeStateStatus` (§3) |
| GraphQL `SinglePullRequestRefresh` | `GitHubSyncClient.fetchPullRequest` | Event Streams event for a PR the latest discovery didn't find | One PR, incl. `mergeStateStatus` (§3) |
| REST `GET /notifications` | `fetchNotifications` | Every sync (conditional, `304` free) | Unread notifications (§5) |
| REST `GET /agents/tasks` | `fetchCopilotTasks` | Every sync (preview) | Copilot cloud agent sessions (§6) |
| REST `GET /repos/{o}/{r}/pulls/{n}` | `fetchFocusedPRDetails` | Focused #1 PR | Branches, body, merge state (§7) |
| REST `GET /repos/{o}/{r}/commits/{sha}/check-runs` | `fetchFocusedPRDetails` | Focused #1 PR | Failing check names (§7) |
| REST `GET /repos/{o}/{r}/issues/{n}/comments` | `fetchRecentComments` | Focused #1 PR, or issue with a mention | Latest comment (§7) |
| GraphQL `FocusedPullRequestActors` / `FocusedIssueActors` | `fetchFocusedTaskActors` | Focused #1 task | Author + initiator (§7) |
| GraphQL `PullRequestMergeOptions` | `fetchPullRequestMergeOptions` | Merge sheet opens | Allowed methods, head SHA (§8) |
| GraphQL `PullRequestPendingWorkflows` | `fetchPullRequestPendingWorkflows` | Approve Workflows | Run IDs to approve (§8) |
| GraphQL `RepoCopilotCapability` | `fetchRepoCopilotCapability` | Copilot delegation sheet (24 h cache) | Copilot availability, agents (§8) |
| REST `GET /user/repos`, `GET /orgs/{org}/repos`, `GET /repos/{o}/{r}/branches` | `fetchWorkspaceRepositories`, `fetchRepoBranches` | Copilot pickers | Repos, branches (§8) |
| REST `GET /user`, `GET /user/orgs` | `GitHubAuthClient` | Sign-in, startup validation | Identity, scopes, workspaces (§9) |
| REST `/event-subscriptions` + SSE | `GitHubEventStreamClient` | Top-ranked open PRs in the queue (preview) | Live PR events (§10) |

---

## 3. Pull Request Fields (Work Searches & Single-PR Refresh)

Requested by `WorkspaceWorkSearch` (`search(type: ISSUE)` → `... on PullRequest`) for the `authoredPRs`, `assignedPRs`, `reviewRequestedPRs`, `mentionedItems`, and `namespaceItems` searches, and by `SinglePullRequestRefresh` (`repository.pullRequest(number:)`). Mapped by `SyncMappers.mapWorkNode` / `mapPRHealth`. Each search selects only the fields its slice needs (`WorkFieldProfile.search`, see [github-api.md §4.2](./github-api.md#42-workspace-data-collection-read-sources)): `reviewDecision`, `mergeable`, `reviewThreads`, and the check rollup are fetched for authored, assigned, and Personal-namespace PRs; `reviewRequests` and the check rollup for review requests; `issueType` for assigned issues.

### 3.1 Identity & Display

| Used today (GraphQL) | Domain property | Drives | REST equivalent |
| :--- | :--- | :--- | :--- |
| `__typename` | `TaskItem.kind` (`.pullRequest` / `.issue`) | Kind-specific signals; canonical ID prefix `pr:` | Search: presence of the `pull_request` object; `GET /pulls/{n}` is PR-only |
| `id` | — (transient) | Keys the `PullRequestMergeStates` follow-up | `node_id` |
| `number` | `TaskItem.number`, `canonicalID` (`pr:{o}/{r}#{n}`) | Cross-source **deduplication**; UI: `PR #418` | `number` |
| `title` | `TaskItem.title` | UI: card title | `title` |
| `url` | `TaskItem.url` | UI: Open on GitHub | `html_url` |
| `state` | `TaskItem.isOpen` | **Eligibility gate** (closed/merged dropped unless an unread notification); every signal requires `isOpen` | `state` (`open`/`closed`) + `merged` / `merged_at` |
| `updatedAt` | `TaskItem.updatedAt` | `time.adjustment` fallback when no human activity; UI: relative time | `updated_at` |
| `repository { name owner { login } }` | `TaskItem.repoOwner`, `repoName`, `canonicalID` | **Workspace scope** filter (`scope.matches(repoOwner:)`); dedup; UI: `owner/repo` | `base.repo.name`, `base.repo.owner.login` (search: parse `repository_url`) |
| `repository.isArchived` | — (filter) | Archived repos are **dropped** in mapping | `base.repo.archived` |
| `author { login }` | `TaskItem.authorLogin` | `isUserPR` fallback (author == viewer); `lastActivityByCurrentUser` fallback | `user.login` |
| `author { __typename }` | `TaskItem.isAuthorBot` (`Bot` or `[bot]` suffix) | `mod.bot_author` (−20) | `user.type == "Bot"` |
| `author { avatarUrl(size: 64) }` | `TaskItem.authorAvatarURL` | UI: author avatar | `user.avatar_url` |
| `additions`, `deletions` | `PRHealth.additions`, `deletions` | `mod.small_pr_quick_win` (+8 when ≤ 150 lines on a review request); UI: `+142 −38` | `additions`, `deletions` on `GET /pulls/{n}` only (**not** in list or search results) |

### 3.2 PR Health

| Used today (GraphQL) | Domain property | Drives | REST equivalent |
| :--- | :--- | :--- | :--- |
| `isDraft` | `PRHealth.isDraft` | `mod.draft_pr` (−35); `pr.draft.ready_for_review` (58); review signals skip drafts; `includeDraftPRs` policy gate; UI: Merge hidden | `draft` |
| `mergeable` (`MERGEABLE` / `CONFLICTING` / `UNKNOWN`) | `PRHealth.mergeableState` | `CONFLICTING` → `pr.authored.merge_conflict` (90); `UNKNOWN` → `.unknown("computing")`; draft-ready requires not conflicting | `mergeable` (`true` / `false` / `null` while computing) on `GET /pulls/{n}` only |
| `mergeStateStatus` (`CLEAN` / `DIRTY` / `BEHIND` / `BLOCKED` / `UNSTABLE`) — **not in work searches**; resolved by `PullRequestMergeStates` for candidates, inline in `SinglePullRequestRefresh` | `PRHealth.mergeableState` (`.clean` / `.conflicting` / `.behind` / `.blocked`) | `pr.authored.ready_to_merge` (62) requires `.clean`; unresolved `MERGEABLE` PRs map to `.unknown("merge_state_unresolved")` | `mergeable_state` (`clean`, `dirty`, `behind`, `blocked`, `unstable`, `has_hooks`, `draft`, `unknown`) on `GET /pulls/{n}` only |
| `reviewDecision` (`APPROVED` / `CHANGES_REQUESTED` / `REVIEW_REQUIRED`) | `PRHealth.reviewDecision` | `pr.authored.changes_requested` (80); ready-to-merge requires `APPROVED`; initiator role `changesRequested` | *GraphQL only* (REST must derive it from `GET /pulls/{n}/reviews` + branch protection rules) |
| `reviewRequests(first: 20) { requestedReviewer { ... on User { login } ... on Team { slug } } }` | `TaskItem.sources` (`.reviewRequestedDirectly` / `.reviewRequestedViaTeam(slug)`) | `pr.review_requested.direct` (75) vs `pr.review_requested.team` (45); small-PR boost; anti-starvation aging; `mod.review_ci_failing`; initiator detection | `GET /pulls/{n}/requested_reviewers` → `users[].login`, `teams[].slug` (also `requested_reviewers` / `requested_teams` on `GET /pulls/{n}`) |
| `reviewThreads(first: 20) { isResolved }` | `PRHealth.hasUnresolvedReviewThreads` | `pr.authored.unresolved_threads` (72); blocks ready-to-merge and draft-ready | *GraphQL only* (REST review comments have no resolved state) |
| `commits(last: 1) { commit { statusCheckRollup { state } } }` | `PRHealth.checksState` (`.passing` / `.failing` / `.pending`) | `pr.authored.ci_failing` (85); `mod.review_ci_failing` (−15); ready-to-merge and draft-ready require `SUCCESS` | *GraphQL only* as one value; REST combines `GET /commits/{sha}/status` (`state`) + `GET /commits/{sha}/check-runs` |
| `statusCheckRollup.contexts(first: 1) { checkRunCountsByState { state count } statusContextCountsByState { state count } }` | `ChecksRollup.failing(count:)` (sum of failing check-run and status counts) | Badge text `N checks failing` | `GET /commits/{sha}/check-runs` (`conclusion`, `status`) + `GET /commits/{sha}/statuses` (`state`) |
| `commits(last: 1) { commit { checkSuites(first: 20) { conclusion workflowRun { databaseId } } } }` + `repository.viewerPermission` (`WRITE`+) | `PRHealth.workflowsAwaitingApprovalCount` | `pr.workflows_awaiting_approval` (88); exempts the bot and draft dampeners; UI: Approve Workflows button | `GET /commits/{sha}/check-suites` (`conclusion: action_required`) or `GET /repos/{o}/{r}/actions/runs?head_sha={sha}&status=action_required` (`id`); permission from `GET /repos/{o}/{r}` → `permissions.push` |

### 3.3 Activity & Workflow Markers

| Used today (GraphQL) | Domain property | Drives | REST equivalent |
| :--- | :--- | :--- | :--- |
| `comments(last: 1) { author { login __typename } updatedAt }` | `TaskItem.lastHumanActivityAt`, `lastActivityByCurrentUser` (newest of comment / review / commit) | `time.adjustment` (freshness +15…0, overdue review +3/day, stale decay); `mod.self_last_actor` (−25); `mention.direct` suppressed when the viewer spoke last | `GET /issues/{n}/comments` (`user.login`, `user.type`, `updated_at`; oldest first, so read the last page) |
| `reviews(last: 1) { author { login __typename } submittedAt updatedAt }` | Same activity sample | Same as above | `GET /pulls/{n}/reviews` (`user`, `submitted_at`; no `updated_at`) |
| `commits(last: 1) { commit { committedDate author { user { login } } } }` | Same activity sample | Same as above | `GET /pulls/{n}/commits` (last item: `commit.committer.date`, `author.login`) |
| `labels(first: 20) { name }` | `WorkflowMetadata.labels` | `mod.parked` (−30: Backlog, Icebox, On hold…); `mod.blocked` (−30: `blocked`); `mod.security_or_bounty` (+25) | `labels[].name` (issue, PR, and search results) |
| `projectItems(first: 10) { fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } } }` — only with `read:project` | `WorkflowMetadata.projectStatuses` | Same markers as labels (`mod.parked`, `mod.blocked`, `mod.security_or_bounty`) | *GraphQL only* per issue/PR (REST Projects endpoints are project-centric) |

---

## 4. Issue Fields (Work Searches)

Requested by `WorkspaceWorkSearch` (`... on Issue`) for `assignedIssues`, `mentionedItems`, and `namespaceItems`. Issues share `__typename`, `number`, `title`, `url`, `state`, `updatedAt`, `repository`, `author`, `labels`, `projectItems`, and `comments(last: 1)` with §3 (same mapping and signals). Issue-only fields:

| Used today (GraphQL) | Domain property | Drives | REST equivalent |
| :--- | :--- | :--- | :--- |
| `issueType { name }` | `IssueMetadata.issueType` | `isEpic` (type `Epic`, or an `epic` label) → assigned-epic index → `mod.epic_sub_issue` (+10) | `type.name` on `GET /issues/{n}` |
| `parent { number repository { name owner { login } } }` × up to 7 levels | `IssueMetadata.ancestorIssueIDs` | `mod.epic_sub_issue` (+10) when any ancestor is an open epic assigned to the viewer | `GET /issues/{n}/parent` (one level per request) |
| `issueDependenciesSummary { blockedBy }` | `IssueMetadata.openBlockerCount` | `mod.blocked` (−30, `Blocked by N open issues`) | `issue_dependencies_summary.blocked_by` on `GET /issues/{n}`; list via `GET /issues/{n}/dependencies/blocked_by` |
| `labels(first: 20) { name }` | `IssueMetadata.labels` (also `WorkflowMetadata.labels`) | `isEpic` (label `epic`); markers as in §3.3 | `labels[].name` |

### 4.1 Search Membership (Which Search Matched)

The search that returned a node is itself a signal source, mapped to `TaskItem.sources`:

| Search alias (query) | `TaskSource` | Drives | REST equivalent |
| :--- | :--- | :--- | :--- |
| `authoredPRs` (`is:pr author:@me`) | `.authoredPR` | `isUserPR` → all `pr.authored.*` signals; `pr.authored.open` (25) | `GET /search/issues?q=is:pr author:@me …` |
| `assignedPRs` (`is:pr assignee:@me`) | `.assignedPR` | `isUserPR`; `pr.assigned.open` (42); initiator `assigned` | `GET /search/issues?q=is:pr assignee:@me …` |
| `reviewRequestedPRs` (`review-requested:@me`) | `.reviewRequestedDirectly` / `.reviewRequestedViaTeam` (from §3.2 `reviewRequests`) | Review signals (§3.2) | `GET /search/issues?q=review-requested:@me …` |
| `assignedIssues` (`is:issue assignee:@me`) | `.assignedIssue` | `issue.assigned` (50); assigned-epic index; stale-backlog decay (−5 after 14 days) | `GET /search/issues?q=is:issue assignee:@me …` |
| `mentionedItems` (`mentions:@me`) | `.directMention` | `mention.direct` (65); exempts drafts from the draft gate; cancels `mod.review_ci_failing` | `GET /search/issues?q=mentions:@me …` |
| `namespaceItems` (`user:<login>`, Personal only) | `.ownedRepository` | `repo.open_pr` (40), `repo.open_issue` (30); enables draft-ready for others' PRs | `GET /search/issues?q=user:<login> is:open …` |

Each source also counts toward `mod.multi_source` (+6 per extra independent channel, cap +12).

---

## 5. Notification Fields (`GET /notifications`)

Requested with `all=false&participating=false&per_page=50` and `If-Modified-Since`. Mapped by `SyncMappers.mapNotification`. **No GraphQL equivalent exists** for notifications.

| Used today (REST) | Domain property | Drives | GraphQL equivalent |
| :--- | :--- | :--- | :--- |
| `id` | `TaskItem.notificationThreadID`; `notif:{id}` canonical ID when the subject isn't an issue/PR | **Eligibility**: closed items stay eligible while unread; UI: Mark Done (`DELETE /notifications/threads/{id}`) | *None* |
| `reason` | `.unreadNotification(reason:)`; `mention` also adds `.directMention` | `notif.unread.author_or_comment` (35) for `author`, `comment`, `ci_activity`, `assign`, `mention`, `review_requested`; otherwise `notif.unread.subscribed` (15, decays −3/day after 3 days) | *None* |
| `updated_at` | `updatedAt`, `lastHumanActivityAt` | `time.adjustment` | *None* |
| `subject.title` | `title` | UI | *None* (the issue/PR `title`) |
| `subject.url` (`/repos/{o}/{r}/pulls/{n}` or `/issues/{n}`), `subject.type` | `kind`, `number`, `canonicalID`, web `url` | **Deduplication** with §3/§4 work items | *None* (the issue/PR `number`) |
| `repository.owner.login`, `repository.name` | `repoOwner`, `repoName` | Workspace scope filter (notifications are account-wide) | *None* |
| `repository.archived` | — (filter) | Archived repos dropped | *None* |
| `repository.html_url` | Fallback `url` for non-issue/PR subjects | UI: Open on GitHub | *None* |

---

## 6. Copilot Cloud Agent Task Fields (`GET /agents/tasks`, Preview)

Mapped by `SyncMappers.mapCopilotTask`. `POST /agents/repos/{o}/{r}/tasks` returns the same shape (only `id` and `html_url` are read, for the new task's card). **No GraphQL equivalent exists.**

| Used today (REST) | Domain property | Drives | GraphQL equivalent |
| :--- | :--- | :--- | :--- |
| `id` | `.copilotAgentTask(taskID:)`; `copilot:{id}` canonical ID when no PR is linked | Dedup; `mod.multi_source` channel | *None* |
| `state` (`queued`, `in_progress`, `waiting_for_user`, `completed`, `failed`, `timed_out`, `idle`, `cancelled`) | `TaskItem.copilotState` | `copilot.waiting_for_user` (95), `copilot.completed_review` (70), `copilot.failed` (68); **eligibility** drops queued/in-progress/cancelled standalone sessions; exempts the bot dampener; blocks draft-ready while running; `isOpen = state != cancelled` | *None* |
| `artifacts[].type == "pull"` → `data.number` (or `data.id`) | `linkedPRNumber`; canonical ID becomes `pr:{o}/{r}#{n}` | **Deduplication** with the PR from §3 (merges Copilot state onto the PR) | *None* |
| `repository.full_name` (or `owner.login` + `name`, then `html_url` / `url` parsing) | `repoOwner`, `repoName` | Workspace scope filter | *None* |
| `repository.archived`, `archived_at` | — (filter) | Archived tasks/repos dropped | *None* |
| `name` (or `prompt`) | `title` | UI | *None* |
| `html_url` | `url` | UI: Open on GitHub | *None* |
| `updated_at` (or `created_at`) | `updatedAt`, `lastHumanActivityAt` | `time.adjustment` | *None* |

---

## 7. Focused #1 Task Enrichment (Lazy)

Fetched only for the focused card, never for queued tasks. Drives UI, not ranking (the Merge button's merge state is the only state it overrides).

### 7.1 `GET /repos/{o}/{r}/pulls/{n}`

| Used today (REST) | Domain property | Drives | GraphQL equivalent |
| :--- | :--- | :--- | :--- |
| `head.ref`, `base.ref` | `FocusedPRDetails.headRefName`, `baseRefName` | UI: `Branch: fix/race → main` bullet | `headRefName`, `baseRefName` |
| `head.sha` | `FocusedPRDetails.headSHA` | Keys the check-runs request | `headRefOid` |
| `mergeable`, `mergeable_state` | `FocusedTaskDetailCore.mergeableState` | UI: **Merge** button (`canMerge` requires `clean`); overrides the search's unresolved state | `mergeable`, `mergeStateStatus` |
| `body` | `FocusedTaskDetailCore.bodyMarkdown` | UI: Markdown snippet | `body` |

### 7.2 `GET /repos/{o}/{r}/commits/{sha}/check-runs?per_page=30`

| Used today (REST) | Domain property | Drives | GraphQL equivalent |
| :--- | :--- | :--- | :--- |
| `check_runs[].name` + `conclusion` (`failure`, `timed_out`, `cancelled`, `action_required`, `startup_failure`) | `CheckRunDetail.name` → `failingCheckNames` | UI: `Failing: swift-test, lint-check` | `statusCheckRollup.contexts { ... on CheckRun { name conclusion } }` |
| `details_url` (or `html_url`), `status` | `CheckRunDetail.detailsURL`, `status` | Carried with each failing check | `detailsUrl`, `status` |

### 7.3 `GET /repos/{o}/{r}/issues/{n}/comments?per_page=10`

| Used today (REST) | Domain property | Drives | GraphQL equivalent |
| :--- | :--- | :--- | :--- |
| `user.login`, `user.type`, `user.avatar_url` | `TaskCommentSummary` author / `isAuthorBot` / avatar | UI: latest human comment; **mentioned** initiator (a comment mentioning the viewer) | `comments(last:) { author { login __typename avatarUrl } }` |
| `body` | `latestCommentBody` | UI: comment preview; `@login` mention detection | `body` |
| `updated_at` | `latestCommentUpdatedAt` | UI: comment time | `updatedAt` |
| `html_url` | Comment URL | UI: link | `url` |

### 7.4 GraphQL `FocusedPullRequestActors` / `FocusedIssueActors`

| Used today (GraphQL) | Domain property | Drives | REST equivalent |
| :--- | :--- | :--- | :--- |
| `author { login __typename avatarUrl(size: 64) }` | `FocusedTaskActors.author` | UI: author chip + avatar | `user` on `GET /pulls/{n}` / `GET /issues/{n}` |
| `reviews(last: 10, states: [CHANGES_REQUESTED]) { author }` | Initiator `changesRequested` | UI: "Changes requested by @x" | `GET /pulls/{n}/reviews` filtered by `state == CHANGES_REQUESTED` |
| `timelineItems(REVIEW_REQUESTED_EVENT) { actor requestedReviewer { User.login Team.slug } }` | Initiator `reviewRequested` | UI: "Review requested by @x" | `GET /issues/{n}/timeline` → `review_requested` events (`actor`, `requested_reviewer`, `requested_team`) |
| `timelineItems(ASSIGNED_EVENT) { actor assignee { User.login } }` | Initiator `assigned` | UI: "Assigned by @x" | `GET /issues/{n}/timeline` → `assigned` events (`actor`, `assignee`) |
| `body` (issues) | `bodyMarkdown` | UI: Markdown snippet | `body` on `GET /issues/{n}` |
| `avatarUrl` values | Avatar image bytes | UI: avatars (fetched without `Authorization`) | `avatar_url` |

---

## 8. Action Support Fields

| Request | Used today | Domain property | Drives | Other-API equivalent |
| :--- | :--- | :--- | :--- | :--- |
| GraphQL `PullRequestMergeOptions` | `mergeCommitAllowed`, `squashMergeAllowed`, `rebaseMergeAllowed` | `PullRequestMergeOptions.allowedMethods` | UI: merge method picker | REST `GET /repos/{o}/{r}` → `allow_merge_commit`, `allow_squash_merge`, `allow_rebase_merge` |
| | `viewerDefaultMergeMethod` | `defaultMethod` | UI: preselected method | *GraphQL only* |
| | `pullRequest.headRefOid` | `headSHA` | `sha` guard on `PUT /pulls/{n}/merge` (`409` if the head moved) | REST `head.sha` |
| GraphQL `PullRequestPendingWorkflows` | `isCrossRepository` | `PullRequestPendingWorkflows.isCrossRepository` | `/approve` (forks) vs `/rerun` fallback (same repo) | REST `head.repo.full_name != base.repo.full_name` |
| | `headRefOid`, `checkSuites(first: 50) { conclusion workflowRun { databaseId } }` | `headSHA`, `runIDs` (`ACTION_REQUIRED`) | `POST /actions/runs/{id}/approve` targets | REST `GET /actions/runs?head_sha={sha}&status=action_required` → `id` |
| GraphQL `RepoCopilotCapability` | `suggestedActors(capabilities: [CAN_BE_ASSIGNED]) { login __typename ... on Bot { id } }` | `RepoCapability.copilotAvailable`, `copilotBotGlobalID` | UI: Delegate to Copilot availability | *GraphQL only* (REST `GET /repos/{o}/{r}/assignees/{assignee}` checks one login) |
| | `defaultBranchRef.name` | `defaultBranch` | UI: base-branch preselection | REST `default_branch` |
| | `object(expression: "HEAD:.github/agents") { ... on Tree { entries { name } } }` | `customAgents` (`*.agent.md` stems) | UI: custom agent picker | REST `GET /repos/{o}/{r}/contents/.github/agents` → `[].name` |
| REST `GET /user/repos?affiliation=owner`, `GET /orgs/{org}/repos` | `name`, `owner.login`, `default_branch`, `private`, `archived`, `pushed_at` | `RepositorySummary` | UI: target repository picker (cached with `ETag`) | GraphQL `viewer.repositories` / `organization.repositories` (`name`, `owner`, `defaultBranchRef`, `isPrivate`, `isArchived`, `pushedAt`) |
| REST `GET /repos/{o}/{r}/branches` | `name` | Branch list | UI: base-branch picker | GraphQL `refs(refPrefix: "refs/heads/") { nodes { name } }` |

---

## 9. Authentication & Workspace Discovery

| Request | Used today | Domain property | Drives | Other-API equivalent |
| :--- | :--- | :--- | :--- | :--- |
| REST `GET /user` | `login` | `AuthenticatedUser.login` | `currentUserLogin` for `isUserPR`, direct review/assignee matching, `lastActivityByCurrentUser`; Personal scope `user:<login>`; account-switch detection | GraphQL `viewer { login }` |
| | `name`, `avatar_url` | `displayName`, `avatarURL` | UI: account chip | `viewer { name avatarUrl }` |
| | Header `X-OAuth-Scopes` (fallback: token response `scope`) | `AuthSession.scopes` | Gates GraphQL `projectItems` (`read:project`); missing-scope warning for bring-your-own tokens | *REST only* (GraphQL has no scope introspection) |
| REST `GET /user/orgs` | `login` | `WorkspaceSummary` (`.organization(login:)`) | Workspace switcher; Org scope `org:<org>` | GraphQL `viewer { organizations { nodes { login } } }` |

---

## 10. Event Streams (Preview)

| Request | Used today | Domain property | Drives | Other-API equivalent |
| :--- | :--- | :--- | :--- | :--- |
| REST `POST/GET/DELETE /event-subscriptions` | `id`, `resource_url`, `event_types`, `created_at`, `expires_at`, `url`, `events_url` | `GitHubEventSubscription` | Subscription lifecycle (renewed within 60 s of `expires_at`, cleaned up on sign-out and LRU eviction) | Repository/org **webhooks** (require a server) |
| SSE `GET /event-subscriptions/{id}/events` | CloudEvent `id`, `type`, `time` | Stream event | Event type (`review.submitted`, `state.changed`, `head.changed`, `merge_conflict`, `check_suite.status.changed`) → re-hydrates that PR's volatile fields (plus content for `head.changed`) in one `WorkHydration` request (§3) | Webhook `pull_request`, `pull_request_review`, `check_suite` events |
| | `data.api_url`, `data.conclusion` | Event target PR, check conclusion | Which PR to refetch; Activity Log text (`check suite failure on …`) | Webhook payload `pull_request.url`, `check_suite.conclusion` |

---

## 11. Signal → Field Reverse Index

Every deterministic ranking signal and the API fields it depends on (base weights from `RankingSignalID.definition`).

| Signal | Weight | Required fields (section) |
| :--- | ---: | :--- |
| `copilot.waiting_for_user` | 95 | `/agents/tasks` `state` (§6) |
| `pr.authored.merge_conflict` | 90 | Authored/assigned search or `author.login`; `mergeable` (§3.2) |
| `pr.workflows_awaiting_approval` | 88 | `checkSuites.conclusion`, `workflowRun.databaseId`, `viewerPermission` (§3.2) |
| `pr.authored.ci_failing` | 85 | `statusCheckRollup.state`, `contexts` (§3.2) |
| `pr.authored.changes_requested` | 80 | `reviewDecision` (§3.2) |
| `pr.review_requested.direct` | 75 | `reviewRequests` (User login), `isDraft` (§3.2) |
| `pr.authored.unresolved_threads` | 72 | `reviewThreads.isResolved` (§3.2) |
| `copilot.completed_review` | 70 | `/agents/tasks` `state` (§6) |
| `copilot.failed` | 68 | `/agents/tasks` `state` (§6) |
| `mention.direct` | 65 | `mentionedItems` search or notification `reason: mention`; `lastActivityByCurrentUser` (§3.3, §4.1, §5) |
| `pr.authored.ready_to_merge` | 62 | `isDraft`, `reviewDecision`, `mergeable` + `mergeStateStatus`, `statusCheckRollup.state`, `reviewThreads` (§3.2) |
| `pr.draft.ready_for_review` | 58 | `isDraft`, `statusCheckRollup.state`, `mergeable`, `reviewDecision`, `reviewThreads`; Copilot `state` (§3.2, §6) |
| `issue.assigned` | 50 | `assignedIssues` search (§4.1) |
| `pr.review_requested.team` | 45 | `reviewRequests` (Team slug) (§3.2) |
| `pr.assigned.open` | 42 | `assignedPRs` search (§4.1) |
| `repo.open_pr` | 40 | `namespaceItems` search (§4.1) |
| `notif.unread.author_or_comment` | 35 | Notification `reason` (§5) |
| `repo.open_issue` | 30 | `namespaceItems` search (§4.1) |
| `pr.authored.open` | 25 | `authoredPRs` search, `isDraft` (§4.1) |
| `notif.unread.subscribed` | 15 | Notification `reason` (§5) |
| `mod.security_or_bounty` | +25 | `labels`, `projectItems` Status (§3.3) |
| `mod.snooze_woke` | +15 | *Local* (snooze state, no API field) |
| `mod.epic_sub_issue` | +10 | `issueType`, `labels`, `parent` chain, `assignedIssues` search (§4) |
| `mod.small_pr_quick_win` | +8 | `additions`, `deletions`, `reviewRequests` (§3) |
| `mod.multi_source` | +6…+12 | Search membership, notifications, Copilot tasks (§4.1, §5, §6) |
| `mod.review_ci_failing` | −15 | `reviewRequests`, `statusCheckRollup.state`, `mentionedItems` (§3.2) |
| `mod.bot_author` | −20 | `author.__typename` / login suffix; Copilot `state`; workflow approval (§3.1) |
| `mod.self_last_actor` | −25 | `comments` / `reviews` / `commits` actors + dates (§3.3) |
| `mod.parked` | −30 | `labels`, `projectItems` Status (§3.3) |
| `mod.blocked` | −30 | `issueDependenciesSummary.blockedBy`, `labels`, `projectItems` Status (§3.3, §4) |
| `mod.draft_pr` | −35 | `isDraft` (§3.2) |
| `time.adjustment` | −15…+18 | `comments` / `reviews` / `commits` dates, `updatedAt`, notification `updated_at` (§3.3, §5) |

Non-signal uses of API data:

| Use | Fields |
| :--- | :--- |
| **Eligibility gate** | `state` / Copilot `state`, notification `id`, `isDraft` (with `includeDraftPRs`), `repository.owner.login` (scope), `isArchived` / `archived` / `archived_at` (dropped in mapping) |
| **Deduplication** (`pr:` / `issue:` canonical IDs) | `repository.owner.login`, `repository.name`, `number`; notification `subject.url`; Copilot `artifacts` PR number |

---

## 12. Response Metadata (Not Task Data)

| Source | Field | Used for |
| :--- | :--- | :--- |
| REST headers | `X-RateLimit-Resource`, `X-RateLimit-Remaining`, `X-RateLimit-Reset`, `Retry-After` | `RateLimitTracker` cooldowns per pool |
| GraphQL body | `rateLimit { cost remaining resetAt }` | GraphQL budget tracking; Activity Log cost |
| REST headers | `ETag`, `Last-Modified` | Conditional requests (`304` costs nothing) via `HTTPValidatorStore` |
| REST headers | `X-Poll-Interval` | Minimum notifications poll interval (≥ 60 s) |
| REST headers | `Link` (`rel="next"`) | REST pagination (`maxRESTPages`) |
| GraphQL body | `pageInfo { hasNextPage endCursor }` | Search pagination (`maxGraphQLPages`), `isTruncated` |
| REST headers | `X-GitHub-SSO` (`required; url=…`) | SAML SSO prompt with the authorization URL |
| GraphQL errors | `type` (`FORBIDDEN`, `RATE_LIMITED`), `message` | SSO and rate-limit detection; partial warnings |
| REST headers | `X-OAuth-Scopes` | Granted scopes (§9) |
