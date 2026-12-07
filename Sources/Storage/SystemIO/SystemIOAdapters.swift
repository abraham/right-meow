public import Foundation
public import Domain
import AppKit

/// Validates that external URLs strictly use `https://` before opening via NSWorkspace.
public struct SystemURLOpener: URLOpening {
    public init() {}

    public func openExternalURL(_ url: URL) async throws {
        guard url.scheme?.lowercased() == "https" else {
            throw SystemIOError.disallowedURLScheme(url.scheme)
        }
        let opened = await MainActor.run {
            NSWorkspace.shared.open(url)
        }
        if !opened {
            throw SystemIOError.openFailed(url)
        }
    }
}

public struct SystemClipboardCopier: ClipboardCopying {
    public init() {}

    public func copyString(_ value: String) async {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
        }
    }
}

/// Actor-isolated, suite-scoped UserDefaults preferences store (off-main).
public actor UserDefaultsPreferencesStore: PreferencesStore {
    private let suiteName: String?
    private let storageKey = "preferences.payload.v1"

    public init(suiteName: String? = "com.abraham.right-meow") {
        self.suiteName = suiteName
    }

    private func makeDefaults() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }

    public func load() async -> AppPreferences {
        assertNotMainThread()
        guard let data = makeDefaults().data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppPreferences.self, from: data)
        else {
            return .default
        }
        return decoded
    }

    @discardableResult
    public func update(_ mutate: @Sendable (inout AppPreferences) -> Void) async -> AppPreferences {
        assertNotMainThread()
        var current = await load()
        mutate(&current)
        current.autoRefreshSeconds = min(max(current.autoRefreshSeconds, 30), 600)
        if let encoded = try? JSONEncoder().encode(current) {
            makeDefaults().set(encoded, forKey: storageKey)
        }
        return current
    }

    public func resetToDefaults() async {
        assertNotMainThread()
        makeDefaults().removeObject(forKey: storageKey)
    }
}

/// In-memory stores for lightweight unit tests; production uses SQLite/Keychain/Disk stores.
public actor InMemoryGitHubCacheStore: GitHubCacheStore {
    private var workspaceItems: [String: WorkspaceCacheSnapshot] = [:]
    private var workspacesList: [WorkspaceSummary] = []
    private var capabilities: [String: RepoCapability] = [:]
    private var reposByScope: [String: [RepositorySummary]] = [:]
    private var accountLogin: String?

    public init() {}

    public func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot {
        assertNotMainThread()
        return workspaceItems[scope.scopeKey] ?? WorkspaceCacheSnapshot()
    }

    public func applySourceSync(
        accountLogin: String,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        items: [TaskItem],
        syncMeta: SourceSyncMetadata
    ) async throws {
        assertNotMainThread()
        self.accountLogin = accountLogin
        workspaceItems[scope.scopeKey] = WorkspaceCacheSnapshot(
            items: items,
            partialWarnings: [],
            lastUpdated: syncMeta.succeededAt ?? syncMeta.attemptedAt
        )
    }

    public func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws {
        assertNotMainThread()
        for (scopeKey, snapshot) in workspaceItems {
            var updatedItems = snapshot.items
            switch patch {
            case .markNotificationRead(let cid, _):
                updatedItems = updatedItems.compactMap { item in
                    guard item.canonicalID == cid else { return item }
                    let remainingSources = item.sources.filter {
                        if case .unreadNotification = $0 { return false }
                        return true
                    }
                    if remainingSources.isEmpty { return nil }
                    return TaskItem(
                        canonicalID: item.canonicalID,
                        repoOwner: item.repoOwner,
                        repoName: item.repoName,
                        kind: item.kind,
                        number: item.number,
                        title: item.title,
                        url: item.url,
                        authorLogin: item.authorLogin,
                        isAuthorBot: item.isAuthorBot,
                        sources: remainingSources,
                        isOpen: item.isOpen,
                        updatedAt: item.updatedAt,
                        lastHumanActivityAt: item.lastHumanActivityAt,
                        lastActivityByCurrentUser: item.lastActivityByCurrentUser,
                        prHealth: item.prHealth,
                        copilotState: item.copilotState,
                        linkedPRNumber: item.linkedPRNumber,
                        linkedIssueNumber: item.linkedIssueNumber,
                        notificationThreadID: nil
                    )
                }
            case .setOpenState(let cid, let isOpen, let updatedAt):
                updatedItems = updatedItems.map { item in
                    guard item.canonicalID == cid else { return item }
                    return TaskItem(
                        canonicalID: item.canonicalID,
                        repoOwner: item.repoOwner,
                        repoName: item.repoName,
                        kind: item.kind,
                        number: item.number,
                        title: item.title,
                        url: item.url,
                        authorLogin: item.authorLogin,
                        isAuthorBot: item.isAuthorBot,
                        sources: item.sources,
                        isOpen: isOpen,
                        updatedAt: updatedAt,
                        lastHumanActivityAt: item.lastHumanActivityAt,
                        lastActivityByCurrentUser: item.lastActivityByCurrentUser,
                        prHealth: item.prHealth,
                        copilotState: item.copilotState,
                        linkedPRNumber: item.linkedPRNumber,
                        linkedIssueNumber: item.linkedIssueNumber,
                        notificationThreadID: item.notificationThreadID
                    )
                }
            case .markReviewed(let cid, _, _, let updatedAt):
                updatedItems = updatedItems.map { item in
                    guard item.canonicalID == cid else { return item }
                    let remaining = item.sources.filter {
                        if case .reviewRequestedDirectly = $0 { return false }
                        if case .reviewRequestedViaTeam = $0 { return false }
                        return true
                    }
                    return TaskItem(
                        canonicalID: item.canonicalID,
                        repoOwner: item.repoOwner,
                        repoName: item.repoName,
                        kind: item.kind,
                        number: item.number,
                        title: item.title,
                        url: item.url,
                        authorLogin: item.authorLogin,
                        isAuthorBot: item.isAuthorBot,
                        sources: remaining,
                        isOpen: item.isOpen,
                        updatedAt: updatedAt,
                        lastHumanActivityAt: item.lastHumanActivityAt,
                        lastActivityByCurrentUser: true,
                        prHealth: item.prHealth,
                        copilotState: item.copilotState,
                        linkedPRNumber: item.linkedPRNumber,
                        linkedIssueNumber: item.linkedIssueNumber,
                        notificationThreadID: item.notificationThreadID
                    )
                }
            case .recordCommented(let cid, let updatedAt):
                updatedItems = updatedItems.map { item in
                    guard item.canonicalID == cid else { return item }
                    return TaskItem(
                        canonicalID: item.canonicalID,
                        repoOwner: item.repoOwner,
                        repoName: item.repoName,
                        kind: item.kind,
                        number: item.number,
                        title: item.title,
                        url: item.url,
                        authorLogin: item.authorLogin,
                        isAuthorBot: item.isAuthorBot,
                        sources: item.sources,
                        isOpen: item.isOpen,
                        updatedAt: updatedAt,
                        lastHumanActivityAt: item.lastHumanActivityAt,
                        lastActivityByCurrentUser: true,
                        prHealth: item.prHealth,
                        copilotState: item.copilotState,
                        linkedPRNumber: item.linkedPRNumber,
                        linkedIssueNumber: item.linkedIssueNumber,
                        notificationThreadID: item.notificationThreadID
                    )
                }
            case .recordCopilotAssigned(let cid, _, let taskID, let updatedAt):
                updatedItems = updatedItems.map { item in
                    guard item.canonicalID == cid else { return item }
                    return TaskItem(
                        canonicalID: item.canonicalID,
                        repoOwner: item.repoOwner,
                        repoName: item.repoName,
                        kind: item.kind,
                        number: item.number,
                        title: item.title,
                        url: item.url,
                        authorLogin: item.authorLogin,
                        isAuthorBot: item.isAuthorBot,
                        sources: item.sources.union([.copilotAgentTask(taskID: taskID)]),
                        isOpen: item.isOpen,
                        updatedAt: updatedAt,
                        lastHumanActivityAt: item.lastHumanActivityAt,
                        lastActivityByCurrentUser: item.lastActivityByCurrentUser,
                        prHealth: item.prHealth,
                        copilotState: .queued,
                        linkedPRNumber: item.linkedPRNumber,
                        linkedIssueNumber: item.linkedIssueNumber,
                        notificationThreadID: item.notificationThreadID
                    )
                }
            }
            workspaceItems[scopeKey] = WorkspaceCacheSnapshot(
                items: updatedItems,
                partialWarnings: snapshot.partialWarnings,
                lastUpdated: snapshot.lastUpdated
            )
        }
    }

    public func recordSourceNotModified(scope: WorkspaceScope, sourceKind: SourceKind, at: Date) async throws {
        assertNotMainThread()
    }

    public func recordSourceFailure(
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        status: SourceSyncStatus,
        httpStatus: Int?,
        message: String,
        nextRetryAt: Date?,
        at: Date
    ) async throws {
        assertNotMainThread()
        let existing = workspaceItems[scope.scopeKey] ?? WorkspaceCacheSnapshot()
        let warning = PartialWarning(id: "\(scope.scopeKey):\(sourceKind.rawValue)", source: sourceKind.rawValue, message: SecretRedactor.redact(message))
        workspaceItems[scope.scopeKey] = WorkspaceCacheSnapshot(
            items: existing.items,
            partialWarnings: existing.partialWarnings + [warning],
            lastUpdated: existing.lastUpdated
        )
    }

    public func saveWorkspaces(_ workspaces: [WorkspaceSummary], syncedAt: Date) async throws {
        assertNotMainThread()
        self.workspacesList = workspaces
    }

    public func loadWorkspaces() async throws -> [WorkspaceSummary] {
        assertNotMainThread()
        return workspacesList
    }

    public func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability? {
        assertNotMainThread()
        return capabilities[repoFullName.lowercased()]
    }

    public func saveRepoCapability(_ capability: RepoCapability, checkedAt: Date, expiresAt: Date) async throws {
        assertNotMainThread()
        capabilities[capability.repoFullName.lowercased()] = capability
    }

    public func saveRepoBranches(repoFullName: String, branches: [String], expiresAt: Date) async throws {
        assertNotMainThread()
        let key = repoFullName.lowercased()
        if let existing = capabilities[key] {
            capabilities[key] = RepoCapability(
                repoFullName: existing.repoFullName,
                copilotAvailable: existing.copilotAvailable,
                copilotBotGlobalID: existing.copilotBotGlobalID,
                defaultBranch: existing.defaultBranch,
                customAgents: existing.customAgents,
                branches: branches
            )
        }
    }

    public func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary] {
        assertNotMainThread()
        return reposByScope[scope.scopeKey] ?? []
    }

    public func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary], fetchedAt: Date) async throws {
        assertNotMainThread()
        reposByScope[scope.scopeKey] = repos
    }

    public func cachedAccountLogin() async throws -> String? {
        assertNotMainThread()
        return accountLogin
    }

    public func purgeAllCachedData() async throws {
        assertNotMainThread()
        workspaceItems.removeAll()
        workspacesList.removeAll()
        capabilities.removeAll()
        reposByScope.removeAll()
        accountLogin = nil
    }
}

public actor InMemoryHTTPValidatorStore: HTTPValidatorStore {
    private var records: [String: HTTPValidatorRecord] = [:]

    public init() {}

    public func validator(for cacheKey: String) async throws -> HTTPValidatorRecord? {
        assertNotMainThread()
        return records[cacheKey]
    }

    public func upsert(_ validator: HTTPValidatorRecord) async throws {
        assertNotMainThread()
        records[validator.cacheKey] = validator
    }

    public func invalidate(scope: WorkspaceScope, sourceKind: SourceKind) async throws {
        assertNotMainThread()
        records = records.filter { !($0.value.scopeKey == scope.scopeKey && $0.value.sourceKind == sourceKind) }
    }

    public func purgeAll() async throws {
        assertNotMainThread()
        records.removeAll()
    }
}

public actor InMemoryArtifactBlobStore: ArtifactBlobStore {
    private var blobs: [String: Data] = [:]

    public init() {}

    public func readBlob(key: String, now: Date) async throws -> Data? {
        assertNotMainThread()
        return blobs[key]
    }

    public func writeBlob(
        _ data: Data,
        kind: ArtifactKind,
        contentType: String,
        ttl: TimeInterval,
        now: Date
    ) async throws -> String {
        assertNotMainThread()
        let key = UUID().uuidString
        blobs[key] = data
        return key
    }

    public func enforceSizeLimit(maxBytes: Int) async throws {
        assertNotMainThread()
    }

    public func purgeAll() async throws {
        assertNotMainThread()
        blobs.removeAll()
    }
}

public actor InMemoryUserStateStore: UserStateStore {
    private var snoozes: [TaskCanonicalID: SnoozedTask] = [:]
    private var diagnostics: [String: Int] = [:]

    public init() {}

    public func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask] {
        assertNotMainThread()
        return snoozes.values.filter { $0.scope == scope && $0.snoozedUntil > now }
    }

    public func allActiveSnoozes(now: Date) async throws -> [SnoozedTask] {
        assertNotMainThread()
        return snoozes.values.filter { $0.snoozedUntil > now }
    }

    public func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date) async throws {
        assertNotMainThread()
        snoozes[canonicalID] = SnoozedTask(
            canonicalID: canonicalID,
            scope: scope,
            title: title,
            snoozedAt: now,
            snoozedUntil: until
        )
    }

    public func unsnooze(canonicalID: TaskCanonicalID) async throws {
        assertNotMainThread()
        snoozes.removeValue(forKey: canonicalID)
    }

    public func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws {
        assertNotMainThread()
        diagnostics["\(signalID):\(event.rawValue)", default: 0] += 1
    }
}

public actor InMemoryActivityLogStore: ActivityLogStore {
    private var entries: [ActivityEntry] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 500) {
        self.maxEntries = maxEntries
    }

    public func append(_ entry: ActivityEntry) async {
        assertNotMainThread()
        let sanitized = ActivityEntry(
            id: entry.id,
            timestamp: entry.timestamp,
            category: entry.category,
            summary: SecretRedactor.redact(entry.summary),
            endpointOrAction: SecretRedactor.redact(entry.endpointOrAction),
            httpStatus: entry.httpStatus,
            durationMilliseconds: entry.durationMilliseconds,
            outcome: entry.outcome,
            redactedDetails: entry.redactedDetails.map(SecretRedactor.redact)
        )
        entries.insert(sanitized, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
    }

    public func recentEntries(filter: ActivityFilter, limit: Int) async throws -> [ActivityEntry] {
        assertNotMainThread()
        let filtered: [ActivityEntry] = switch filter {
        case .all:
            entries
        case .api:
            entries.filter { $0.category == .api }
        case .actions:
            entries.filter { $0.category == .action }
        case .errors:
            entries.filter { $0.outcome == .error || $0.outcome == .warning }
        }
        return Array(filtered.prefix(limit))
    }

    public func clearAll() async throws {
        assertNotMainThread()
        entries.removeAll()
    }
}

public actor InMemoryTokenStore: TokenStore {
    private var session: AuthSession?

    public init(initialSession: AuthSession? = nil) {
        self.session = initialSession
    }

    public func loadSession() async throws -> AuthSession? {
        assertNotMainThread()
        return session
    }

    public func saveSession(_ session: AuthSession) async throws {
        assertNotMainThread()
        self.session = session
    }

    public func clearSession() async throws {
        assertNotMainThread()
        self.session = nil
    }
}
