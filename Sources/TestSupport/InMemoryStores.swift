package import Domain
package import Foundation
package import Storage

// In-memory stores for unit tests and `--uitesting` launches. Production always uses SQLite, Keychain, and disk stores;
// caches and validators should use `GitHubCacheDatabase(inMemory:)` rather than a hand-written double.

package actor InMemoryArtifactBlobStore: ArtifactBlobStore {
    private var blobs: [String: Data] = [:]

    package init() {}

    package func readBlob(key: String, now: Date) async throws -> Data? {
        assertNotMainThread()
        return blobs[key]
    }

    package func writeBlob(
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

    package func enforceSizeLimit(maxBytes: Int) async throws {
        assertNotMainThread()
    }

    package func purgeAll() async throws {
        assertNotMainThread()
        blobs.removeAll()
    }
}

package actor InMemoryUserStateStore: UserStateStore {
    private var snoozes: [TaskCanonicalID: SnoozedTask] = [:]
    private var diagnostics: [String: Int] = [:]

    package init() {}

    package func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask] {
        assertNotMainThread()
        return snoozes.values.filter { $0.scope == scope && $0.snoozedUntil > now }
    }

    package func allActiveSnoozes(now: Date) async throws -> [SnoozedTask] {
        assertNotMainThread()
        return snoozes.values.filter { $0.snoozedUntil > now }
    }

    package func snooze(canonicalID: TaskCanonicalID, scope: WorkspaceScope, title: String, until: Date, now: Date)
        async throws
    {
        assertNotMainThread()
        snoozes[canonicalID] = SnoozedTask(
            canonicalID: canonicalID,
            scope: scope,
            title: title,
            snoozedAt: now,
            snoozedUntil: until
        )
    }

    package func unsnooze(canonicalID: TaskCanonicalID) async throws {
        assertNotMainThread()
        snoozes.removeValue(forKey: canonicalID)
    }

    package func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws {
        assertNotMainThread()
        diagnostics["\(signalID):\(event.rawValue)", default: 0] += 1
    }
}

package actor InMemoryActivityLogStore: ActivityLogStore {
    private var entries: [ActivityEntry] = []
    private let maxEntries: Int

    package init(maxEntries: Int = 500) {
        self.maxEntries = maxEntries
    }

    package func append(_ entry: ActivityEntry) async {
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
            redactedDetails: entry.redactedDetails.map(SecretRedactor.redact),
            webURL: entry.webURL.flatMap { URL(string: SecretRedactor.redact($0.absoluteString)) }
        )
        entries.insert(sanitized, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
    }

    package func recentEntries(filter: ActivityFilter, limit: Int) async throws -> [ActivityEntry] {
        assertNotMainThread()
        let filtered: [ActivityEntry] =
            switch filter {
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

    package func clearAll() async throws {
        assertNotMainThread()
        entries.removeAll()
    }
}

package actor InMemoryTokenStore: TokenStore {
    private var session: AuthSession?

    package init(initialSession: AuthSession? = nil) {
        self.session = initialSession
    }

    package func loadSession() async throws -> AuthSession? {
        assertNotMainThread()
        return session
    }

    package func saveSession(_ session: AuthSession) async throws {
        assertNotMainThread()
        self.session = session
    }

    package func clearSession() async throws {
        assertNotMainThread()
        self.session = nil
    }
}
