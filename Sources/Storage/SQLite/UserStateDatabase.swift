package import Domain
package import Foundation
import GRDB

/// Durable SQLite WAL database (`user-state.sqlite`) for snoozes, bounded redacted activity log, and diagnostics.
package final class UserStateDatabase: UserStateStore, ActivityLogStore, Sendable {
    private let writer: any DatabaseWriter
    private let maxActivityEntries: Int

    package init(databaseURL: URL, maxActivityEntries: Int = 500) throws {
        assertNotMainThread()
        let fm = FileManager.default
        let dir = databaseURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        // Backup existing durable DB before running migrations.
        if fm.fileExists(atPath: databaseURL.path) {
            let backupURL = databaseURL.appendingPathExtension("bak")
            try? fm.removeItem(at: backupURL)
            try? fm.copyItem(at: databaseURL, to: backupURL)
        }

        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }
        let pool = try DatabasePool(path: databaseURL.path, configuration: config)
        StoragePaths.applyOwnerOnlyPermissions(to: databaseURL)
        try Self.migrator.migrate(pool)
        self.writer = pool
        self.maxActivityEntries = maxActivityEntries
    }

    package init(inMemory: Bool = true, maxActivityEntries: Int = 500) throws {
        assertNotMainThread()
        precondition(inMemory, "Use init(databaseURL:) for on-disk databases.")
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }
        let queue = try DatabaseQueue(configuration: config)
        try Self.migrator.migrate(queue)
        self.writer = queue
        self.maxActivityEntries = maxActivityEntries
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_user_state") { db in
            try db.execute(
                sql: """
                        CREATE TABLE snoozed_tasks (
                            canonical_id   TEXT PRIMARY KEY,
                            scope_key      TEXT NOT NULL,
                            task_title     TEXT NOT NULL,
                            snoozed_at     REAL NOT NULL,
                            snoozed_until  REAL NOT NULL,
                            woken_at       REAL
                        );
                        CREATE INDEX idx_snoozed_scope ON snoozed_tasks(scope_key, snoozed_until);

                        CREATE TABLE activity_log (
                            id                 INTEGER PRIMARY KEY AUTOINCREMENT,
                            entry_uuid         TEXT NOT NULL,
                            timestamp          REAL NOT NULL,
                            category           TEXT NOT NULL,
                            summary            TEXT NOT NULL,
                            endpoint_or_action TEXT NOT NULL,
                            http_status        INTEGER,
                            duration_ms        INTEGER,
                            outcome            TEXT NOT NULL,
                            redacted_details   TEXT
                        );
                        CREATE INDEX idx_activity_log_ts ON activity_log(timestamp DESC, id DESC);

                        CREATE TABLE ranking_diagnostics (
                            signal_id        TEXT PRIMARY KEY,
                            shown_as_top     INTEGER NOT NULL DEFAULT 0,
                            acted_count      INTEGER NOT NULL DEFAULT 0,
                            skipped_count    INTEGER NOT NULL DEFAULT 0,
                            snoozed_count    INTEGER NOT NULL DEFAULT 0,
                            updated_at       REAL NOT NULL
                        );
                    """)
        }
        migrator.registerMigration("v2_activity_web_url") { db in
            try db.execute(sql: "ALTER TABLE activity_log ADD COLUMN web_url TEXT;")
        }
        return migrator
    }

    // MARK: - UserStateStore

    package func activeSnoozes(scope: WorkspaceScope, now: Date) async throws -> [SnoozedTask] {
        assertNotMainThread()
        let scopeKey = scope.scopeKey
        let nowEpoch = now.timeIntervalSince1970
        return try await writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                        SELECT canonical_id, scope_key, task_title, snoozed_at, snoozed_until, woken_at
                        FROM snoozed_tasks
                        WHERE scope_key = ? AND snoozed_until > ?
                        ORDER BY snoozed_until ASC
                    """,
                arguments: [scopeKey, nowEpoch]
            )
            return rows.compactMap(Self.decodeSnoozedTask)
        }
    }

    package func allActiveSnoozes(now: Date) async throws -> [SnoozedTask] {
        assertNotMainThread()
        let nowEpoch = now.timeIntervalSince1970
        return try await writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                        SELECT canonical_id, scope_key, task_title, snoozed_at, snoozed_until, woken_at
                        FROM snoozed_tasks
                        WHERE snoozed_until > ?
                        ORDER BY snoozed_until ASC
                    """,
                arguments: [nowEpoch]
            )
            return rows.compactMap(Self.decodeSnoozedTask)
        }
    }

    package func recentlyExpiredSnoozes(scope: WorkspaceScope, within window: TimeInterval, now: Date) async throws
        -> [SnoozedTask]
    {
        assertNotMainThread()
        let scopeKey = scope.scopeKey
        let nowEpoch = now.timeIntervalSince1970
        let earliestEpoch = nowEpoch - max(window, 0)
        return try await writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                        SELECT canonical_id, scope_key, task_title, snoozed_at, snoozed_until, woken_at
                        FROM snoozed_tasks
                        WHERE scope_key = ? AND snoozed_until <= ? AND snoozed_until >= ?
                        ORDER BY snoozed_until DESC
                    """,
                arguments: [scopeKey, nowEpoch, earliestEpoch]
            )
            return rows.compactMap(Self.decodeSnoozedTask)
        }
    }

    package func snooze(
        canonicalID: TaskCanonicalID,
        scope: WorkspaceScope,
        title: String,
        until: Date,
        now: Date
    ) async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(
                sql: """
                        INSERT INTO snoozed_tasks (canonical_id, scope_key, task_title, snoozed_at, snoozed_until, woken_at)
                        VALUES (?, ?, ?, ?, ?, NULL)
                        ON CONFLICT(canonical_id) DO UPDATE SET
                            scope_key = excluded.scope_key,
                            task_title = excluded.task_title,
                            snoozed_at = excluded.snoozed_at,
                            snoozed_until = excluded.snoozed_until,
                            woken_at = NULL
                    """,
                arguments: [
                    canonicalID.rawValue,
                    scope.scopeKey,
                    title,
                    now.timeIntervalSince1970,
                    until.timeIntervalSince1970,
                ]
            )
        }
    }

    package func unsnooze(canonicalID: TaskCanonicalID) async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(
                sql: "DELETE FROM snoozed_tasks WHERE canonical_id = ?",
                arguments: [canonicalID.rawValue]
            )
        }
    }

    package func recordRankingDiagnostic(signalID: String, event: DiagnosticEvent, now: Date) async throws {
        assertNotMainThread()
        let column: String =
            switch event {
            case .shownAsTop: "shown_as_top"
            case .acted: "acted_count"
            case .skipped: "skipped_count"
            case .snoozed: "snoozed_count"
            }
        try await writer.write { db in
            try db.execute(
                sql: """
                        INSERT INTO ranking_diagnostics (signal_id, \(column), updated_at)
                        VALUES (?, 1, ?)
                        ON CONFLICT(signal_id) DO UPDATE SET
                            \(column) = ranking_diagnostics.\(column) + 1,
                            updated_at = excluded.updated_at
                    """,
                arguments: [signalID, now.timeIntervalSince1970]
            )
        }
    }

    package func rankingDiagnostics() async throws -> [RankingDiagnosticRecord] {
        assertNotMainThread()
        return try await writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                        SELECT signal_id, shown_as_top, acted_count, skipped_count, snoozed_count, updated_at
                        FROM ranking_diagnostics
                        ORDER BY signal_id ASC
                    """
            )
            return rows.compactMap { row in
                guard let signalID: String = row["signal_id"],
                    let updatedAt: Double = row["updated_at"]
                else {
                    return nil
                }
                return RankingDiagnosticRecord(
                    signalID: signalID,
                    shownAsTop: row["shown_as_top"] ?? 0,
                    actedCount: row["acted_count"] ?? 0,
                    skippedCount: row["skipped_count"] ?? 0,
                    snoozedCount: row["snoozed_count"] ?? 0,
                    updatedAt: Date(timeIntervalSince1970: updatedAt)
                )
            }
        }
    }

    // MARK: - ActivityLogStore

    package func append(_ entry: ActivityEntry) async {
        assertNotMainThread()
        let redactedSummary = SecretRedactor.redact(entry.summary)
        let redactedEndpoint = SecretRedactor.redact(entry.endpointOrAction)
        let redactedDetails = entry.redactedDetails.map(SecretRedactor.redact)
        let redactedWebURL = entry.webURL.map { SecretRedactor.redact($0.absoluteString) }
        let cap = maxActivityEntries

        try? await writer.write { db in
            try db.execute(
                sql: """
                        INSERT INTO activity_log (
                            entry_uuid, timestamp, category, summary, endpoint_or_action,
                            http_status, duration_ms, outcome, redacted_details, web_url
                        )
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    entry.id.uuidString,
                    entry.timestamp.timeIntervalSince1970,
                    entry.category.rawValue,
                    redactedSummary,
                    redactedEndpoint,
                    entry.httpStatus,
                    entry.durationMilliseconds,
                    entry.outcome.rawValue,
                    redactedDetails,
                    redactedWebURL,
                ]
            )
            // Enforce strict FIFO cap atomically in the same transaction.
            try db.execute(
                sql: """
                        DELETE FROM activity_log
                        WHERE id NOT IN (
                            SELECT id FROM activity_log ORDER BY timestamp DESC, id DESC LIMIT ?
                        )
                    """,
                arguments: [cap]
            )
        }
    }

    package func recentEntries(filter: ActivityFilter, limit: Int) async throws -> [ActivityEntry] {
        assertNotMainThread()
        return try await writer.read { db in
            let whereClause: String
            var arguments: [any DatabaseValueConvertible] = []
            switch filter {
            case .all:
                whereClause = ""
            case .api:
                whereClause = "WHERE category = ?"
                arguments.append(ActivityCategory.api.rawValue)
            case .actions:
                whereClause = "WHERE category = ?"
                arguments.append(ActivityCategory.action.rawValue)
            case .errors:
                whereClause = "WHERE outcome IN (?, ?)"
                arguments.append(ActivityOutcome.error.rawValue)
                arguments.append(ActivityOutcome.warning.rawValue)
            }
            arguments.append(limit)
            let rows = try Row.fetchAll(
                db,
                sql: """
                        SELECT entry_uuid, timestamp, category, summary, endpoint_or_action,
                               http_status, duration_ms, outcome, redacted_details, web_url
                        FROM activity_log
                        \(whereClause)
                        ORDER BY timestamp DESC, id DESC
                        LIMIT ?
                    """,
                arguments: StatementArguments(arguments)
            )
            return rows.compactMap(Self.decodeActivityEntry)
        }
    }

    package func clearAll() async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM activity_log")
        }
    }

    // MARK: - Row Decoding

    private static func decodeSnoozedTask(_ row: Row) -> SnoozedTask? {
        guard let canonicalID: String = row["canonical_id"],
            let scopeKey: String = row["scope_key"],
            let title: String = row["task_title"],
            let snoozedAt: Double = row["snoozed_at"],
            let snoozedUntil: Double = row["snoozed_until"],
            let scope = parseScopeKey(scopeKey)
        else {
            return nil
        }
        let wokenAt: Double? = row["woken_at"]
        return SnoozedTask(
            canonicalID: TaskCanonicalID(canonicalID),
            scope: scope,
            title: title,
            snoozedAt: Date(timeIntervalSince1970: snoozedAt),
            snoozedUntil: Date(timeIntervalSince1970: snoozedUntil),
            wokenAt: wokenAt.map(Date.init(timeIntervalSince1970:))
        )
    }

    private static func decodeActivityEntry(_ row: Row) -> ActivityEntry? {
        guard let uuidString: String = row["entry_uuid"],
            let uuid = UUID(uuidString: uuidString),
            let timestamp: Double = row["timestamp"],
            let categoryRaw: String = row["category"],
            let category = ActivityCategory(rawValue: categoryRaw),
            let summary: String = row["summary"],
            let endpoint: String = row["endpoint_or_action"],
            let outcomeRaw: String = row["outcome"],
            let outcome = ActivityOutcome(rawValue: outcomeRaw)
        else {
            return nil
        }
        return ActivityEntry(
            id: uuid,
            timestamp: Date(timeIntervalSince1970: timestamp),
            category: category,
            summary: summary,
            endpointOrAction: endpoint,
            httpStatus: row["http_status"],
            durationMilliseconds: row["duration_ms"],
            outcome: outcome,
            redactedDetails: row["redacted_details"],
            webURL: (row["web_url"] as String?).flatMap(URL.init(string:))
        )
    }

    static func parseScopeKey(_ key: String) -> WorkspaceScope? {
        if key.hasPrefix("personal:") {
            return .personal(ownerLogin: String(key.dropFirst("personal:".count)))
        }
        if key.hasPrefix("org:") {
            return .organization(login: String(key.dropFirst("org:".count)))
        }
        return nil
    }
}
