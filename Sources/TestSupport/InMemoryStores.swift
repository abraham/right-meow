public import Foundation
public import Domain
public import Storage

// In-memory stores for unit tests and `--uitesting` launches. Production always uses SQLite, Keychain, and disk stores;
// caches and validators should use `GitHubCacheDatabase(inMemory:)` rather than a hand-written double.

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
