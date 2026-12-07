public import Foundation
public import Domain

public struct SnoozedTask: Identifiable, Equatable, Sendable {
    public var id: TaskCanonicalID { canonicalID }
    public let canonicalID: TaskCanonicalID
    public let scope: WorkspaceScope
    public let title: String
    public let snoozedAt: Date
    public let snoozedUntil: Date
    public let wokenAt: Date?

    public init(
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

public enum DiagnosticEvent: String, Sendable {
    case shownAsTop
    case acted
    case skipped
    case snoozed
}

/// Identifies one cached sync slice (`entity_sources`, `source_sync_state`, `http_validators`).
/// Raw values are persisted in SQLite and must not change.
public enum SourceKind: String, CaseIterable, Equatable, Sendable {
    case authoredPR = "authored_pr"
    case assignedPR = "assigned_pr"
    case reviewRequested = "review_requested"
    case assignedIssue = "assigned_issue"
    case mention
    case graphQLWork = "graphql_work"
    case graphQLPartial = "graphql_partial"
    case notifications
    case copilotTasks = "copilot_tasks"
    case workspaceRepos = "workspace_repos"
    case repoBranches = "repo_branches"
}

public struct HTTPValidatorRecord: Equatable, Sendable {
    public let cacheKey: String
    public let scopeKey: String
    public let sourceKind: SourceKind
    public let requestFingerprint: String
    public let etag: String?
    public let lastModified: String?
    public let pollIntervalSeconds: Int?
    public let fetchedAt: Date
    public let nextEligibleAt: Date
    public let rateLimitRemaining: Int?
    public let rateLimitResetAt: Date?

    public init(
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

public enum SourceSyncStatus: String, Codable, Equatable, Sendable {
    case ok
    case rateLimited = "rate_limited"
    case ssoRequired = "sso_required"
    case permissionDenied = "permission_denied"
    case error
}

public struct SourceSyncMetadata: Equatable, Sendable {
    public let status: SourceSyncStatus
    public let attemptedAt: Date
    public let succeededAt: Date?
    public let nextRetryAt: Date?
    public let httpStatus: Int?
    public let errorMessage: String?
    public let pagesFetched: Int
    public let isTruncated: Bool

    public init(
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

public struct WorkspaceCacheSnapshot: Equatable, Sendable {
    public let items: [TaskItem]
    public let partialWarnings: [PartialWarning]
    public let lastUpdated: Date?

    public init(items: [TaskItem] = [], partialWarnings: [PartialWarning] = [], lastUpdated: Date? = nil) {
        self.items = items
        self.partialWarnings = partialWarnings
        self.lastUpdated = lastUpdated
    }
}

public enum ArtifactKind: String, Codable, Equatable, Sendable {
    case markdownBody = "markdown_body"
    case commentThread = "comment_thread"
    case prChecksDetail = "pr_checks_detail"
    case avatar
}

public enum SystemIOError: Error, Equatable, Sendable {
    case disallowedURLScheme(String?)
    case openFailed(URL)
}

public enum CacheMutationPatch: Equatable, Sendable {
    case markNotificationRead(canonicalID: TaskCanonicalID, scope: WorkspaceScope)
    case setOpenState(canonicalID: TaskCanonicalID, isOpen: Bool, updatedAt: Date)
    case markReviewed(canonicalID: TaskCanonicalID, scope: WorkspaceScope, decision: ReviewDecision, updatedAt: Date)
    case recordCommented(canonicalID: TaskCanonicalID, updatedAt: Date)
    case recordCopilotAssigned(canonicalID: TaskCanonicalID, scope: WorkspaceScope, taskID: String, updatedAt: Date)
}

public protocol GitHubCacheStore: Sendable {
    func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot
    func applySourceSync(
        accountLogin: String,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        items: [TaskItem],
        syncMeta: SourceSyncMetadata
    ) async throws
    func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws
    func recordSourceNotModified(scope: WorkspaceScope, sourceKind: SourceKind, at: Date) async throws
    func recordSourceFailure(
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        status: SourceSyncStatus,
        httpStatus: Int?,
        message: String,
        nextRetryAt: Date?,
        at: Date
    ) async throws
    func saveWorkspaces(_ workspaces: [WorkspaceSummary], syncedAt: Date) async throws
    func loadWorkspaces() async throws -> [WorkspaceSummary]
    func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability?
    func saveRepoCapability(_ capability: RepoCapability, checkedAt: Date, expiresAt: Date) async throws
    func saveRepoBranches(repoFullName: String, branches: [String], expiresAt: Date) async throws
    func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary]
    func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary], fetchedAt: Date) async throws
    func cachedAccountLogin() async throws -> String?
    func purgeAllCachedData() async throws
}

public protocol HTTPValidatorStore: Sendable {
    func validator(for cacheKey: String) async throws -> HTTPValidatorRecord?
    func upsert(_ validator: HTTPValidatorRecord) async throws
    func invalidate(scope: WorkspaceScope, sourceKind: SourceKind) async throws
    func purgeAll() async throws
}

public protocol ArtifactBlobStore: Sendable {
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

public protocol UserStateStore: Sendable {
    func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask]
    func allActiveSnoozes(now: Date) async throws -> [SnoozedTask]
    func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date) async throws
    func unsnooze(canonicalID: TaskCanonicalID) async throws
    func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws
}

public protocol ActivityLogStore: Sendable {
    func append(_ entry: ActivityEntry) async
    func recentEntries(filter: ActivityFilter, limit: Int) async throws -> [ActivityEntry]
    func clearAll() async throws
}

public protocol TokenStore: Sendable {
    func loadSession() async throws -> AuthSession?
    func saveSession(_ session: AuthSession) async throws
    func clearSession() async throws
}

public protocol PreferencesStore: Sendable {
    func load() async -> AppPreferences
    @discardableResult
    func update(_ mutate: @Sendable (inout AppPreferences) -> Void) async -> AppPreferences
    func resetToDefaults() async
}

public protocol URLOpening: Sendable {
    func openExternalURL(_ url: URL) async throws
}

public protocol ClipboardCopying: Sendable {
    func copyString(_ value: String) async
}
