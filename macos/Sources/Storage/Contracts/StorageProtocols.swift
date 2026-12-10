package import Domain
package import Foundation

package struct SnoozedTask: Identifiable, Equatable, Sendable {
    package var id: TaskCanonicalID { canonicalID }
    package let canonicalID: TaskCanonicalID
    package let scope: WorkspaceScope
    package let title: String
    package let snoozedAt: Date
    package let snoozedUntil: Date
    package let wokenAt: Date?

    package init(
        canonicalID: TaskCanonicalID,
        scope: WorkspaceScope,
        title: String,
        snoozedAt: Date,
        snoozedUntil: Date,
        wokenAt: Date? = nil
    ) {
        self.canonicalID = canonicalID
        self.scope = scope
        self.title = title
        self.snoozedAt = snoozedAt
        self.snoozedUntil = snoozedUntil
        self.wokenAt = wokenAt
    }
}

package enum DiagnosticEvent: String, Sendable {
    case shownAsTop
    case acted
    case skipped
    case snoozed
}

package struct RankingDiagnosticRecord: Equatable, Sendable {
    package let signalID: String
    package let shownAsTop: Int
    package let actedCount: Int
    package let skippedCount: Int
    package let snoozedCount: Int
    package let updatedAt: Date

    package init(
        signalID: String,
        shownAsTop: Int,
        actedCount: Int,
        skippedCount: Int,
        snoozedCount: Int,
        updatedAt: Date
    ) {
        self.signalID = signalID
        self.shownAsTop = shownAsTop
        self.actedCount = actedCount
        self.skippedCount = skippedCount
        self.snoozedCount = snoozedCount
        self.updatedAt = updatedAt
    }
}

/// Identifies one cached sync slice (`entity_sources`, `source_sync_state`, `http_validators`).
/// Raw values are persisted in SQLite and must not change.
package enum SourceKind: String, CaseIterable, Equatable, Sendable {
    case authoredPR = "authored_pr"
    case assignedPR = "assigned_pr"
    case reviewRequested = "review_requested"
    case assignedIssue = "assigned_issue"
    case mention
    case ownedRepo = "owned_repo"
    case graphQLWork = "graphql_work"
    case graphQLPartial = "graphql_partial"
    case notifications
    case copilotTasks = "copilot_tasks"
    case workspaceRepos = "workspace_repos"
    case repoBranches = "repo_branches"
}

package struct HTTPValidatorRecord: Equatable, Sendable {
    package let cacheKey: String
    package let scopeKey: String
    package let sourceKind: SourceKind
    package let requestFingerprint: String
    package let etag: String?
    package let lastModified: String?
    package let pollIntervalSeconds: Int?
    package let fetchedAt: Date
    package let nextEligibleAt: Date
    package let rateLimitRemaining: Int?
    package let rateLimitResetAt: Date?

    package init(
        cacheKey: String,
        scopeKey: String,
        sourceKind: SourceKind,
        requestFingerprint: String,
        etag: String? = nil,
        lastModified: String? = nil,
        pollIntervalSeconds: Int? = nil,
        fetchedAt: Date,
        nextEligibleAt: Date,
        rateLimitRemaining: Int? = nil,
        rateLimitResetAt: Date? = nil
    ) {
        self.cacheKey = cacheKey
        self.scopeKey = scopeKey
        self.sourceKind = sourceKind
        self.requestFingerprint = requestFingerprint
        self.etag = etag
        self.lastModified = lastModified
        self.pollIntervalSeconds = pollIntervalSeconds
        self.fetchedAt = fetchedAt
        self.nextEligibleAt = nextEligibleAt
        self.rateLimitRemaining = rateLimitRemaining
        self.rateLimitResetAt = rateLimitResetAt
    }
}

package enum SourceSyncStatus: String, Codable, Equatable, Sendable {
    case ok
    case rateLimited = "rate_limited"
    case ssoRequired = "sso_required"
    case permissionDenied = "permission_denied"
    case error
}

package struct SourceSyncMetadata: Equatable, Sendable {
    package let status: SourceSyncStatus
    package let attemptedAt: Date
    package let succeededAt: Date?
    package let nextRetryAt: Date?
    package let httpStatus: Int?
    package let errorMessage: String?
    package let pagesFetched: Int
    package let isTruncated: Bool

    package init(
        status: SourceSyncStatus = .ok,
        attemptedAt: Date = Date(),
        succeededAt: Date? = nil,
        nextRetryAt: Date? = nil,
        httpStatus: Int? = nil,
        errorMessage: String? = nil,
        pagesFetched: Int = 1,
        isTruncated: Bool = false
    ) {
        self.status = status
        self.attemptedAt = attemptedAt
        self.succeededAt = succeededAt
        self.nextRetryAt = nextRetryAt
        self.httpStatus = httpStatus
        self.errorMessage = errorMessage
        self.pagesFetched = pagesFetched
        self.isTruncated = isTruncated
    }
}

package struct WorkspaceCacheSnapshot: Equatable, Sendable {
    package let items: [TaskItem]
    package let partialWarnings: [PartialWarning]
    package let lastUpdated: Date?

    package init(items: [TaskItem] = [], partialWarnings: [PartialWarning] = [], lastUpdated: Date? = nil) {
        self.items = items
        self.partialWarnings = partialWarnings
        self.lastUpdated = lastUpdated
    }
}

package enum ArtifactKind: String, Codable, Equatable, Sendable {
    case markdownBody = "markdown_body"
    case commentThread = "comment_thread"
    case prChecksDetail = "pr_checks_detail"
    case avatar
}

package enum SystemIOError: Error, Equatable, Sendable {
    case disallowedURLScheme(String?)
    case openFailed(URL)
}

package enum CacheMutationPatch: Equatable, Sendable {
    case markNotificationDone(canonicalID: TaskCanonicalID, scope: WorkspaceScope)
    case setOpenState(canonicalID: TaskCanonicalID, isOpen: Bool, updatedAt: Date)
    case markReviewed(canonicalID: TaskCanonicalID, scope: WorkspaceScope, decision: ReviewDecision, updatedAt: Date)
    case markWorkflowsApproved(canonicalID: TaskCanonicalID, updatedAt: Date)
    case recordCommented(canonicalID: TaskCanonicalID, updatedAt: Date)
    case recordCopilotAssigned(canonicalID: TaskCanonicalID, scope: WorkspaceScope, taskID: String, updatedAt: Date)
}

package protocol GitHubCacheStore: NodeCacheStore {
    func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot
    func applySourceSync(
        accountLogin: String,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        items: [TaskItem],
        syncMeta: SourceSyncMetadata
    ) async throws
    /// Updates cached rows for an existing PR in `scope` (e.g. after an Event Streams refresh)
    /// without altering slice provenance (`sources_json`), `source_sync_state`, or unrelated entities.
    func updateCachedPullRequest(_ item: TaskItem, scope: WorkspaceScope, fetchedAt: Date) async throws
    func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws
    func recordSourceNotModified(scope: WorkspaceScope, sourceKind: SourceKind, at: Date) async throws
    func recordSourceFailure(
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        status: SourceSyncStatus,
        httpStatus: Int?,
        message: String,
        nextRetryAt: Date?,
        actionURL: URL?,
        at: Date
    ) async throws
    func clearSourceFailure(scope: WorkspaceScope, sourceKind: SourceKind, at: Date?) async throws
    func clearTransientSourceRetries(scope: WorkspaceScope) async throws
    func sourceNextRetryDates(scope: WorkspaceScope) async throws -> [SourceKind: Date]
    func saveWorkspaces(_ workspaces: [WorkspaceSummary], syncedAt: Date) async throws
    func loadWorkspaces() async throws -> [WorkspaceSummary]
    func updateWorkspaceSSOStatus(scope: WorkspaceScope, status: WorkspaceSSOStatus) async throws
    func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability?
    func saveRepoCapability(_ capability: RepoCapability, checkedAt: Date, expiresAt: Date) async throws
    func saveRepoBranches(repoFullName: String, branches: [String], expiresAt: Date) async throws
    /// Last stored branch list regardless of expiry, for reuse when GitHub answers `304 Not Modified`.
    func loadRepoBranches(repoFullName: String) async throws -> [String]
    func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary]
    func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary], fetchedAt: Date) async throws
    func cachedAccountLogin() async throws -> String?
    func purgeAllCachedData() async throws
}

extension GitHubCacheStore {
    package func recordSourceFailure(
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        status: SourceSyncStatus,
        httpStatus: Int?,
        message: String,
        nextRetryAt: Date?,
        at: Date
    ) async throws {
        try await recordSourceFailure(
            scope: scope,
            sourceKind: sourceKind,
            status: status,
            httpStatus: httpStatus,
            message: message,
            nextRetryAt: nextRetryAt,
            actionURL: nil,
            at: at
        )
    }
}

package protocol HTTPValidatorStore: Sendable {
    func validator(for cacheKey: String) async throws -> HTTPValidatorRecord?
    func upsert(_ validator: HTTPValidatorRecord) async throws
    func invalidate(scope: WorkspaceScope, sourceKind: SourceKind) async throws
    func purgeAll() async throws
}

package protocol ArtifactBlobStore: Sendable {
    func readBlob(key: String, now: Date) async throws -> Data?
    func writeBlob(
        _ data: Data,
        kind: ArtifactKind,
        contentType: String,
        ttl: TimeInterval,
        now: Date
    ) async throws -> String
    func enforceSizeLimit(maxBytes: Int) async throws
    func purgeAll() async throws
}

package protocol UserStateStore: Sendable {
    func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask]
    func allActiveSnoozes(now: Date) async throws -> [SnoozedTask]
    func recentlyExpiredSnoozes(scope: WorkspaceScope, within window: TimeInterval, now: Date) async throws
        -> [SnoozedTask]
    func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date) async throws
    func unsnooze(canonicalID: TaskCanonicalID) async throws
    func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws
    func rankingDiagnostics() async throws -> [RankingDiagnosticRecord]
}

package protocol ActivityLogStore: Sendable {
    func append(_ entry: ActivityEntry) async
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
    @discardableResult
    func update(_ mutate: @Sendable (inout AppPreferences) -> Void) async -> AppPreferences
    func resetToDefaults() async
}

package protocol URLOpening: Sendable {
    func openExternalURL(_ url: URL) async throws
}

package protocol ClipboardCopying: Sendable {
    func copyString(_ value: String) async
}
