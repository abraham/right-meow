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

/// Temporary in-memory stores for scaffolding & deterministic tests; SQLite/Keychain implementations follow in Step 1/2.
public actor InMemoryGitHubCacheStore: GitHubCacheStore {
    private var workspaceItems: [String: WorkspaceCacheSnapshot] = [:]
    private var capabilities: [String: RepoCapability] = [:]
    private var reposByScope: [String: [RepositorySummary]] = [:]

    public init() {}

    public func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot {
        assertNotMainThread()
        return workspaceItems[scope.scopeKey] ?? WorkspaceCacheSnapshot()
    }

    public func saveWorkspaceItems(scope: WorkspaceScope, items: [TaskItem], updatedAt: Date) async throws {
        assertNotMainThread()
        workspaceItems[scope.scopeKey] = WorkspaceCacheSnapshot(items: items, partialWarnings: [], lastUpdated: updatedAt)
    }

    public func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability? {
        assertNotMainThread()
        return capabilities[repoFullName.lowercased()]
    }

    public func saveRepoCapability(_ capability: RepoCapability) async throws {
        assertNotMainThread()
        capabilities[capability.repoFullName.lowercased()] = capability
    }

    public func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary] {
        assertNotMainThread()
        return reposByScope[scope.scopeKey] ?? []
    }

    public func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary]) async throws {
        assertNotMainThread()
        reposByScope[scope.scopeKey] = repos
    }

    public func purgeAllCachedData() async throws {
        assertNotMainThread()
        workspaceItems.removeAll()
        capabilities.removeAll()
        reposByScope.removeAll()
    }
}

public actor InMemoryUserStateStore: UserStateStore {
    private var snoozes: [TaskCanonicalID: SnoozedTask] = [:]

    public init() {}

    public func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask] {
        assertNotMainThread()
        return snoozes.values.filter { $0.scope == scope && $0.snoozedUntil > now }
    }

    public func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date) async throws {
        assertNotMainThread()
        snoozes[canonicalID] = SnoozedTask(
            canonicalID: canonicalID,
            scope: scope,
            title: title,
            snoozedAt: Date(),
            snoozedUntil: until
        )
    }

    public func unsnooze(canonicalID: TaskCanonicalID) async throws {
        assertNotMainThread()
        snoozes.removeValue(forKey: canonicalID)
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
        entries.insert(entry, at: 0)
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
