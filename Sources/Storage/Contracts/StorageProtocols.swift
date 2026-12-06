public import Foundation
public import Domain

public struct SnoozedTask: Identifiable, Equatable, Sendable {
    public var id: TaskCanonicalID { canonicalID }
    public let canonicalID: TaskCanonicalID
    public let scope: WorkspaceScope
    public let title: String
    public let snoozedAt: Date
    public let snoozedUntil: Date

    public init(
        canonicalID: TaskCanonicalID,
        scope: WorkspaceScope,
        title: String,
        snoozedAt: Date,
        snoozedUntil: Date
    ) {
        self.canonicalID = canonicalID
        self.scope = scope
        self.title = title
        self.snoozedAt = snoozedAt
        self.snoozedUntil = snoozedUntil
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

public enum SystemIOError: Error, Equatable, Sendable {
    case disallowedURLScheme(String?)
    case openFailed(URL)
}

public protocol GitHubCacheStore: Sendable {
    func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot
    func saveWorkspaceItems(scope: WorkspaceScope, items: [TaskItem], updatedAt: Date) async throws
    func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability?
    func saveRepoCapability(_ capability: RepoCapability) async throws
    func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary]
    func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary]) async throws
    func purgeAllCachedData() async throws
}

public protocol UserStateStore: Sendable {
    func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask]
    func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date) async throws
    func unsnooze(canonicalID: TaskCanonicalID) async throws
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
