public import Foundation
public import Domain
import GRDB

/// Rebuildable SQLite WAL cache (`github-cache.sqlite`) with self-healing corruption recovery.
public final class GitHubCacheDatabase: GitHubCacheStore, HTTPValidatorStore, Sendable {
    internal let writer: any DatabaseWriter
    public let didSelfHealOnOpen: Bool

    public init(databaseURL: URL, blobsDirectoryURL: URL? = nil) throws {
        assertNotMainThread()
        let fm = FileManager.default
        let dir = databaseURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        do {
            let pool = try Self.openAndMigratePool(at: databaseURL)
            StoragePaths.applyOwnerOnlyPermissions(to: databaseURL)
            self.writer = pool
            self.didSelfHealOnOpen = false
        } catch {
            // Rebuildable cache: delete corrupted SQLite + WAL/SHM + optional blobs and recreate cleanly.
            Self.removeDatabaseFiles(at: databaseURL, blobsDirectoryURL: blobsDirectoryURL)
            let pool = try Self.openAndMigratePool(at: databaseURL)
            StoragePaths.applyOwnerOnlyPermissions(to: databaseURL)
            self.writer = pool
            self.didSelfHealOnOpen = true
        }
    }

    public init(inMemory: Bool = true) throws {
        assertNotMainThread()
        precondition(inMemory, "Use init(databaseURL:) for on-disk cache databases.")
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }
        let queue = try DatabaseQueue(configuration: config)
        try Self.migrator.migrate(queue)
        self.writer = queue
        self.didSelfHealOnOpen = false
    }

    private static func openAndMigratePool(at databaseURL: URL) throws -> DatabasePool {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }
        let pool = try DatabasePool(path: databaseURL.path, configuration: config)
        try pool.read { db in
            let check = try String.fetchOne(db, sql: "PRAGMA quick_check;")
            if check != "ok" {
                throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: "quick_check failed: \(check ?? "nil")")
            }
        }
        try migrator.migrate(pool)
        return pool
    }

    private static func removeDatabaseFiles(at databaseURL: URL, blobsDirectoryURL: URL?) {
        let fm = FileManager.default
        let sidecars = [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm"),
        ]
        for file in sidecars {
            try? fm.removeItem(at: file)
        }
        if let blobsDirectoryURL {
            try? fm.removeItem(at: blobsDirectoryURL)
            try? fm.createDirectory(at: blobsDirectoryURL, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blobsDirectoryURL.path)
        }
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_github_cache") { db in
            try db.execute(sql: """
                CREATE TABLE http_validators (
                    cache_key             TEXT PRIMARY KEY,
                    scope_key             TEXT NOT NULL,
                    source_kind           TEXT NOT NULL,
                    request_fingerprint   TEXT NOT NULL,
                    etag                  TEXT,
                    last_modified         TEXT,
                    poll_interval_seconds INTEGER,
                    fetched_at            REAL NOT NULL,
                    next_eligible_at      REAL NOT NULL,
                    rate_limit_remaining  INTEGER,
                    rate_limit_reset_at   REAL
                );
                CREATE INDEX idx_http_validators_scope ON http_validators(scope_key, source_kind);

                CREATE TABLE workspaces (
                    scope_key       TEXT PRIMARY KEY,
                    kind            TEXT NOT NULL,
                    login           TEXT NOT NULL,
                    display_name    TEXT,
                    avatar_blob_key TEXT,
                    sso_status      TEXT NOT NULL DEFAULT 'ok',
                    queued_count    INTEGER NOT NULL DEFAULT 0,
                    last_synced_at  REAL
                );

                CREATE TABLE cached_entities (
                    canonical_id                   TEXT PRIMARY KEY,
                    account_login                  TEXT NOT NULL,
                    repo_owner                     TEXT NOT NULL,
                    repo_name                      TEXT NOT NULL,
                    kind                           TEXT NOT NULL,
                    number                         INTEGER,
                    title                          TEXT NOT NULL,
                    url                            TEXT NOT NULL,
                    author_login                   TEXT NOT NULL,
                    is_author_bot                  INTEGER NOT NULL DEFAULT 0,
                    is_open                        INTEGER NOT NULL DEFAULT 1,
                    updated_at                     REAL NOT NULL,
                    last_human_activity_at         REAL,
                    last_activity_by_current_user  INTEGER NOT NULL DEFAULT 0,
                    pr_health_json                 TEXT,
                    copilot_state                  TEXT,
                    linked_pr_number               INTEGER,
                    linked_issue_number            INTEGER,
                    notification_thread_id         TEXT,
                    fetched_at                     REAL NOT NULL
                );
                CREATE INDEX idx_entities_owner ON cached_entities(repo_owner COLLATE NOCASE, is_open);

                CREATE TABLE entity_sources (
                    canonical_id      TEXT NOT NULL REFERENCES cached_entities(canonical_id) ON DELETE CASCADE,
                    scope_key         TEXT NOT NULL,
                    source_kind       TEXT NOT NULL,
                    source_payload    TEXT NOT NULL,
                    source_updated_at REAL NOT NULL,
                    fetched_at        REAL NOT NULL,
                    PRIMARY KEY (canonical_id, scope_key, source_kind, source_payload)
                );
                CREATE INDEX idx_entity_sources_slice ON entity_sources(scope_key, source_kind);

                CREATE TABLE source_sync_state (
                    scope_key         TEXT NOT NULL,
                    source_kind       TEXT NOT NULL,
                    status            TEXT NOT NULL,
                    last_attempt_at   REAL NOT NULL,
                    last_success_at   REAL,
                    next_retry_at     REAL,
                    http_status       INTEGER,
                    error_message     TEXT,
                    pages_fetched     INTEGER NOT NULL DEFAULT 0,
                    is_truncated      INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (scope_key, source_kind)
                );

                CREATE TABLE repo_capabilities (
                    repo_full_name         TEXT PRIMARY KEY,
                    copilot_available      INTEGER NOT NULL,
                    copilot_bot_global_id  TEXT,
                    default_branch         TEXT,
                    custom_agents_json     TEXT,
                    branches_json          TEXT,
                    branches_expires_at    REAL,
                    checked_at             REAL NOT NULL,
                    expires_at             REAL NOT NULL
                );

                CREATE TABLE workspace_repos (
                    repo_full_name  TEXT PRIMARY KEY,
                    scope_key       TEXT NOT NULL,
                    default_branch  TEXT,
                    is_private      INTEGER NOT NULL DEFAULT 0,
                    pushed_at       REAL,
                    fetched_at      REAL NOT NULL
                );
                CREATE INDEX idx_workspace_repos_scope ON workspace_repos(scope_key, pushed_at DESC);

                CREATE TABLE artifact_index (
                    blob_key          TEXT PRIMARY KEY,
                    artifact_kind     TEXT NOT NULL,
                    content_type      TEXT NOT NULL,
                    byte_size         INTEGER NOT NULL,
                    created_at        REAL NOT NULL,
                    last_accessed_at  REAL NOT NULL,
                    expires_at        REAL NOT NULL
                );
                CREATE INDEX idx_artifact_lru ON artifact_index(last_accessed_at ASC);
            """)
        }
        return migrator
    }

    // MARK: - GitHubCacheStore

    public func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot {
        assertNotMainThread()
        let owner = scope.ownerLogin
        let scopeKey = scope.scopeKey
        return try await writer.read { db in
            let entityRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM cached_entities
                    WHERE repo_owner = ? COLLATE NOCASE
                    ORDER BY updated_at DESC
                """,
                arguments: [owner]
            )
            let sourceRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT canonical_id, source_payload FROM entity_sources
                    WHERE scope_key = ?
                """,
                arguments: [scopeKey]
            )
            var sourcesByID: [String: Set<TaskSource>] = [:]
            let decoder = JSONDecoder()
            for row in sourceRows {
                if let cid: String = row["canonical_id"],
                   let payload: String = row["source_payload"],
                   let data = payload.data(using: .utf8),
                   let decoded = try? decoder.decode(TaskSource.self, from: data) {
                    sourcesByID[cid, default: []].insert(decoded)
                }
            }

            let items = entityRows.compactMap { row -> TaskItem? in
                Self.decodeEntity(row, sources: sourcesByID[row["canonical_id"] ?? ""] ?? [])
            }

            let syncRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT source_kind, status, last_success_at, error_message
                    FROM source_sync_state
                    WHERE scope_key = ?
                """,
                arguments: [scopeKey]
            )
            var warnings: [PartialWarning] = []
            var latestSuccess: Double?
            for row in syncRows {
                if let ts: Double = row["last_success_at"] {
                    latestSuccess = max(latestSuccess ?? ts, ts)
                }
                let statusRaw: String = row["status"]
                if statusRaw != SourceSyncStatus.ok.rawValue {
                    let source: String = row["source_kind"]
                    let msg: String = row["error_message"] ?? "Source degraded (\(statusRaw))"
                    warnings.append(PartialWarning(id: "\(scopeKey):\(source)", source: source, message: msg))
                }
            }
            return WorkspaceCacheSnapshot(
                items: items,
                partialWarnings: warnings,
                lastUpdated: latestSuccess.map(Date.init(timeIntervalSince1970:))
            )
        }
    }

    public func applySourceSync(
        accountLogin: String,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        items: [TaskItem],
        syncMeta: SourceSyncMetadata
    ) async throws {
        assertNotMainThread()
        let scopeKey = scope.scopeKey
        let nowEpoch = syncMeta.attemptedAt.timeIntervalSince1970
        let encoder = JSONEncoder()

        try await writer.write { db in
            // 1. Replace source slice atomically when pagination completed without truncation.
            if !syncMeta.isTruncated {
                try db.execute(
                    sql: "DELETE FROM entity_sources WHERE scope_key = ? AND source_kind = ?",
                    arguments: [scopeKey, sourceKind.rawValue]
                )
            }

            // 2. Upsert canonical entities and source slices.
            for item in items {
                let prHealthJSON: String? = item.prHealth.flatMap { health in
                    try? String(data: encoder.encode(CodablePRHealth(health)), encoding: .utf8)
                }
                try db.execute(
                    sql: """
                        INSERT INTO cached_entities (
                            canonical_id, account_login, repo_owner, repo_name, kind, number, title, url,
                            author_login, is_author_bot, is_open, updated_at, last_human_activity_at,
                            last_activity_by_current_user, pr_health_json, copilot_state, linked_pr_number,
                            linked_issue_number, notification_thread_id, fetched_at
                        )
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(canonical_id) DO UPDATE SET
                            account_login = excluded.account_login,
                            title = excluded.title,
                            url = excluded.url,
                            is_open = excluded.is_open,
                            updated_at = MAX(cached_entities.updated_at, excluded.updated_at),
                            last_human_activity_at = COALESCE(excluded.last_human_activity_at, cached_entities.last_human_activity_at),
                            last_activity_by_current_user = excluded.last_activity_by_current_user,
                            pr_health_json = COALESCE(excluded.pr_health_json, cached_entities.pr_health_json),
                            copilot_state = COALESCE(excluded.copilot_state, cached_entities.copilot_state),
                            linked_pr_number = COALESCE(excluded.linked_pr_number, cached_entities.linked_pr_number),
                            linked_issue_number = COALESCE(excluded.linked_issue_number, cached_entities.linked_issue_number),
                            notification_thread_id = COALESCE(excluded.notification_thread_id, cached_entities.notification_thread_id),
                            fetched_at = excluded.fetched_at
                    """,
                    arguments: [
                        item.canonicalID.rawValue,
                        accountLogin,
                        item.repoOwner,
                        item.repoName,
                        item.kind.rawValue,
                        item.number,
                        item.title,
                        item.url.absoluteString,
                        item.authorLogin,
                        item.isAuthorBot ? 1 : 0,
                        item.isOpen ? 1 : 0,
                        item.updatedAt.timeIntervalSince1970,
                        item.lastHumanActivityAt?.timeIntervalSince1970,
                        item.lastActivityByCurrentUser ? 1 : 0,
                        prHealthJSON,
                        item.copilotState?.rawValue,
                        item.linkedPRNumber,
                        item.linkedIssueNumber,
                        item.notificationThreadID,
                        nowEpoch,
                    ]
                )

                for source in item.sources {
                    if let payloadData = try? encoder.encode(source),
                       let payload = String(data: payloadData, encoding: .utf8) {
                        try db.execute(
                            sql: """
                                INSERT OR REPLACE INTO entity_sources (
                                    canonical_id, scope_key, source_kind, source_payload, source_updated_at, fetched_at
                                )
                                VALUES (?, ?, ?, ?, ?, ?)
                            """,
                            arguments: [
                                item.canonicalID.rawValue,
                                scopeKey,
                                sourceKind.rawValue,
                                payload,
                                item.updatedAt.timeIntervalSince1970,
                                nowEpoch,
                            ]
                        )
                    }
                }
            }

            // 3. Garbage-collect orphaned entities with zero remaining source slices (zero ghost tasks).
            if !syncMeta.isTruncated {
                try db.execute(sql: """
                    DELETE FROM cached_entities
                    WHERE canonical_id NOT IN (SELECT DISTINCT canonical_id FROM entity_sources)
                """)
            }

            // 4. Record source sync state.
            try db.execute(
                sql: """
                    INSERT INTO source_sync_state (
                        scope_key, source_kind, status, last_attempt_at, last_success_at,
                        next_retry_at, http_status, error_message, pages_fetched, is_truncated
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(scope_key, source_kind) DO UPDATE SET
                        status = excluded.status,
                        last_attempt_at = excluded.last_attempt_at,
                        last_success_at = COALESCE(excluded.last_success_at, source_sync_state.last_success_at),
                        next_retry_at = excluded.next_retry_at,
                        http_status = excluded.http_status,
                        error_message = excluded.error_message,
                        pages_fetched = excluded.pages_fetched,
                        is_truncated = excluded.is_truncated
                """,
                arguments: [
                    scopeKey,
                    sourceKind.rawValue,
                    syncMeta.status.rawValue,
                    nowEpoch,
                    (syncMeta.succeededAt ?? syncMeta.attemptedAt).timeIntervalSince1970,
                    syncMeta.nextRetryAt?.timeIntervalSince1970,
                    syncMeta.httpStatus,
                    syncMeta.errorMessage.map(SecretRedactor.redact),
                    syncMeta.pagesFetched,
                    syncMeta.isTruncated ? 1 : 0,
                ]
            )
        }
    }

    public func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws {
        assertNotMainThread()
        try await writer.write { db in
            switch patch {
            case .markNotificationRead(let canonicalID, let scope):
                try db.execute(
                    sql: "DELETE FROM entity_sources WHERE canonical_id = ? AND scope_key = ? AND source_kind = ?",
                    arguments: [canonicalID.rawValue, scope.scopeKey, SourceKind.notifications.rawValue]
                )
                try db.execute(
                    sql: "UPDATE cached_entities SET notification_thread_id = NULL WHERE canonical_id = ?",
                    arguments: [canonicalID.rawValue]
                )
                try db.execute(sql: """
                    DELETE FROM cached_entities
                    WHERE canonical_id = ?
                      AND canonical_id NOT IN (SELECT DISTINCT canonical_id FROM entity_sources)
                """, arguments: [canonicalID.rawValue])

            case .setOpenState(let canonicalID, let isOpen, let updatedAt):
                try db.execute(
                    sql: "UPDATE cached_entities SET is_open = ?, updated_at = ? WHERE canonical_id = ?",
                    arguments: [isOpen ? 1 : 0, updatedAt.timeIntervalSince1970, canonicalID.rawValue]
                )

            case .markReviewed(let canonicalID, let scope, let decision, let updatedAt):
                try db.execute(
                    sql: "DELETE FROM entity_sources WHERE canonical_id = ? AND scope_key = ? AND source_kind = ?",
                    arguments: [canonicalID.rawValue, scope.scopeKey, SourceKind.reviewRequested.rawValue]
                )
                if let existingJSON: String = try String.fetchOne(
                    db,
                    sql: "SELECT pr_health_json FROM cached_entities WHERE canonical_id = ?",
                    arguments: [canonicalID.rawValue]
                ),
                   let data = existingJSON.data(using: .utf8),
                   let existing = try? JSONDecoder().decode(CodablePRHealth.self, from: data) {
                    let existingDomain = existing.toDomain()
                    let patched = PRHealth(
                        isDraft: existingDomain.isDraft,
                        mergeableState: existingDomain.mergeableState,
                        checksState: existingDomain.checksState,
                        reviewDecision: .known(decision),
                        hasUnresolvedReviewThreads: existingDomain.hasUnresolvedReviewThreads,
                        additions: existingDomain.additions,
                        deletions: existingDomain.deletions
                    )
                    let patchedJSON = (try? JSONEncoder().encode(CodablePRHealth(patched))).flatMap { String(data: $0, encoding: .utf8) }
                    try db.execute(
                        sql: "UPDATE cached_entities SET pr_health_json = ?, updated_at = ? WHERE canonical_id = ?",
                        arguments: [patchedJSON, updatedAt.timeIntervalSince1970, canonicalID.rawValue]
                    )
                } else {
                    try db.execute(
                        sql: "UPDATE cached_entities SET updated_at = ? WHERE canonical_id = ?",
                        arguments: [updatedAt.timeIntervalSince1970, canonicalID.rawValue]
                    )
                }

            case .recordCommented(let canonicalID, let updatedAt):
                try db.execute(
                    sql: """
                        UPDATE cached_entities
                        SET last_activity_by_current_user = 1, updated_at = ?
                        WHERE canonical_id = ?
                    """,
                    arguments: [updatedAt.timeIntervalSince1970, canonicalID.rawValue]
                )

            case .recordCopilotAssigned(let canonicalID, let scope, let taskID, let updatedAt):
                let epoch = updatedAt.timeIntervalSince1970
                try db.execute(
                    sql: "UPDATE cached_entities SET copilot_state = 'queued', updated_at = ? WHERE canonical_id = ?",
                    arguments: [epoch, canonicalID.rawValue]
                )
                let source = TaskSource.copilotAgentTask(taskID: taskID)
                if let data = try? JSONEncoder().encode(source),
                   let payload = String(data: data, encoding: .utf8) {
                    try db.execute(
                        sql: """
                            INSERT OR REPLACE INTO entity_sources (
                                canonical_id, scope_key, source_kind, source_payload, source_updated_at, fetched_at
                            )
                            VALUES (?, ?, 'copilot_tasks', ?, ?, ?)
                        """,
                        arguments: [canonicalID.rawValue, scope.scopeKey, payload, epoch, epoch]
                    )
                }
            }
        }
    }

    public func recordSourceNotModified(scope: WorkspaceScope, sourceKind: SourceKind, at: Date) async throws {
        assertNotMainThread()
        let epoch = at.timeIntervalSince1970
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO source_sync_state (
                        scope_key, source_kind, status, last_attempt_at, last_success_at,
                        next_retry_at, http_status, error_message, pages_fetched, is_truncated
                    )
                    VALUES (?, ?, 'ok', ?, ?, NULL, 304, NULL, 0, 0)
                    ON CONFLICT(scope_key, source_kind) DO UPDATE SET
                        status = 'ok',
                        last_attempt_at = excluded.last_attempt_at,
                        last_success_at = excluded.last_success_at,
                        next_retry_at = NULL,
                        http_status = 304,
                        error_message = NULL
                """,
                arguments: [scope.scopeKey, sourceKind.rawValue, epoch, epoch]
            )
        }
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
        let redacted = SecretRedactor.redact(message)
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO source_sync_state (
                        scope_key, source_kind, status, last_attempt_at, last_success_at,
                        next_retry_at, http_status, error_message, pages_fetched, is_truncated
                    )
                    VALUES (?, ?, ?, ?, NULL, ?, ?, ?, 0, 0)
                    ON CONFLICT(scope_key, source_kind) DO UPDATE SET
                        status = excluded.status,
                        last_attempt_at = excluded.last_attempt_at,
                        next_retry_at = excluded.next_retry_at,
                        http_status = excluded.http_status,
                        error_message = excluded.error_message
                """,
                arguments: [
                    scope.scopeKey,
                    sourceKind.rawValue,
                    status.rawValue,
                    at.timeIntervalSince1970,
                    nextRetryAt?.timeIntervalSince1970,
                    httpStatus,
                    redacted,
                ]
            )
        }
    }

    public func saveWorkspaces(_ workspaces: [WorkspaceSummary], syncedAt: Date) async throws {
        assertNotMainThread()
        let epoch = syncedAt.timeIntervalSince1970
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM workspaces")
            for ws in workspaces {
                let kind: String = switch ws.scope {
                case .personal: "personal"
                case .organization: "organization"
                }
                try db.execute(
                    sql: """
                        INSERT INTO workspaces (scope_key, kind, login, display_name, sso_status, queued_count, last_synced_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        ws.scope.scopeKey,
                        kind,
                        ws.scope.ownerLogin,
                        ws.displayName,
                        ws.ssoStatus.rawValue,
                        ws.queuedCount,
                        epoch,
                    ]
                )
            }
        }
    }

    public func loadWorkspaces() async throws -> [WorkspaceSummary] {
        assertNotMainThread()
        return try await writer.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM workspaces ORDER BY kind DESC, login COLLATE NOCASE ASC")
            return rows.compactMap { row in
                guard let kind: String = row["kind"],
                      let login: String = row["login"]
                else { return nil }
                let scope: WorkspaceScope = (kind == "personal") ? .personal(ownerLogin: login) : .organization(login: login)
                let ssoRaw: String = row["sso_status"] ?? "ok"
                return WorkspaceSummary(
                    scope: scope,
                    displayName: row["display_name"],
                    queuedCount: row["queued_count"] ?? 0,
                    ssoStatus: WorkspaceSSOStatus(rawValue: ssoRaw) ?? .ok
                )
            }
        }
    }

    public func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability? {
        assertNotMainThread()
        let key = repoFullName.lowercased()
        let nowEpoch = now.timeIntervalSince1970
        return try await writer.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM repo_capabilities WHERE repo_full_name = ? AND expires_at > ?",
                arguments: [key, nowEpoch]
            ) else {
                return nil
            }
            let decoder = JSONDecoder()
            let agents: [String] = (row["custom_agents_json"] as String?)
                .flatMap { $0.data(using: .utf8) }
                .flatMap { try? decoder.decode([String].self, from: $0) } ?? []
            let branchesExpiresAt: Double? = row["branches_expires_at"]
            let branches: [String]
            if let exp = branchesExpiresAt, exp > nowEpoch {
                branches = (row["branches_json"] as String?)
                    .flatMap { $0.data(using: .utf8) }
                    .flatMap { try? decoder.decode([String].self, from: $0) } ?? []
            } else {
                branches = []
            }
            return RepoCapability(
                repoFullName: key,
                copilotAvailable: (row["copilot_available"] as Int? ?? 0) != 0,
                copilotBotGlobalID: row["copilot_bot_global_id"],
                defaultBranch: row["default_branch"],
                customAgents: agents,
                branches: branches
            )
        }
    }

    public func saveRepoCapability(_ capability: RepoCapability, checkedAt: Date, expiresAt: Date) async throws {
        assertNotMainThread()
        let encoder = JSONEncoder()
        let agentsJSON = (try? encoder.encode(capability.customAgents)).flatMap { String(data: $0, encoding: .utf8) }
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO repo_capabilities (
                        repo_full_name, copilot_available, copilot_bot_global_id, default_branch,
                        custom_agents_json, checked_at, expires_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(repo_full_name) DO UPDATE SET
                        copilot_available = excluded.copilot_available,
                        copilot_bot_global_id = excluded.copilot_bot_global_id,
                        default_branch = excluded.default_branch,
                        custom_agents_json = excluded.custom_agents_json,
                        checked_at = excluded.checked_at,
                        expires_at = excluded.expires_at
                """,
                arguments: [
                    capability.repoFullName.lowercased(),
                    capability.copilotAvailable ? 1 : 0,
                    capability.copilotBotGlobalID,
                    capability.defaultBranch,
                    agentsJSON,
                    checkedAt.timeIntervalSince1970,
                    expiresAt.timeIntervalSince1970,
                ]
            )
        }
    }

    public func saveRepoBranches(repoFullName: String, branches: [String], expiresAt: Date) async throws {
        assertNotMainThread()
        let branchesJSON = (try? JSONEncoder().encode(branches)).flatMap { String(data: $0, encoding: .utf8) }
        try await writer.write { db in
            try db.execute(
                sql: """
                    UPDATE repo_capabilities
                    SET branches_json = ?, branches_expires_at = ?
                    WHERE repo_full_name = ?
                """,
                arguments: [branchesJSON, expiresAt.timeIntervalSince1970, repoFullName.lowercased()]
            )
        }
    }

    public func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary] {
        assertNotMainThread()
        return try await writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT repo_full_name, default_branch, is_private, pushed_at
                    FROM workspace_repos
                    WHERE scope_key = ?
                    ORDER BY pushed_at DESC
                """,
                arguments: [scope.scopeKey]
            )
            return rows.compactMap { row in
                guard let fullName: String = row["repo_full_name"] else { return nil }
                let parts = fullName.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return nil }
                let pushedAt: Double? = row["pushed_at"]
                return RepositorySummary(
                    owner: parts[0],
                    name: parts[1],
                    defaultBranch: row["default_branch"],
                    isPrivate: (row["is_private"] as Int? ?? 0) != 0,
                    pushedAt: pushedAt.map(Date.init(timeIntervalSince1970:))
                )
            }
        }
    }

    public func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary], fetchedAt: Date) async throws {
        assertNotMainThread()
        let epoch = fetchedAt.timeIntervalSince1970
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM workspace_repos WHERE scope_key = ?", arguments: [scope.scopeKey])
            for repo in repos {
                try db.execute(
                    sql: """
                        INSERT OR REPLACE INTO workspace_repos (
                            repo_full_name, scope_key, default_branch, is_private, pushed_at, fetched_at
                        )
                        VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        repo.fullName.lowercased(),
                        scope.scopeKey,
                        repo.defaultBranch,
                        repo.isPrivate ? 1 : 0,
                        repo.pushedAt?.timeIntervalSince1970,
                        epoch,
                    ]
                )
            }
        }
    }

    public func cachedAccountLogin() async throws -> String? {
        assertNotMainThread()
        return try await writer.read { db in
            if let login = try String.fetchOne(db, sql: "SELECT account_login FROM cached_entities LIMIT 1") {
                return login
            }
            return try String.fetchOne(db, sql: "SELECT login FROM workspaces WHERE kind = 'personal' LIMIT 1")
        }
    }

    public func purgeAllCachedData() async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(sql: """
                DELETE FROM entity_sources;
                DELETE FROM cached_entities;
                DELETE FROM source_sync_state;
                DELETE FROM workspaces;
                DELETE FROM repo_capabilities;
                DELETE FROM workspace_repos;
                DELETE FROM http_validators;
                DELETE FROM artifact_index;
            """)
        }
    }

    // MARK: - HTTPValidatorStore

    public func validator(for cacheKey: String) async throws -> HTTPValidatorRecord? {
        assertNotMainThread()
        return try await writer.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM http_validators WHERE cache_key = ?",
                arguments: [cacheKey]
            ),
                let sourceKind = SourceKind(rawValue: row["source_kind"])
            else {
                return nil
            }
            let rateLimitReset: Double? = row["rate_limit_reset_at"]
            return HTTPValidatorRecord(
                cacheKey: row["cache_key"],
                scopeKey: row["scope_key"],
                sourceKind: sourceKind,
                requestFingerprint: row["request_fingerprint"],
                etag: row["etag"],
                lastModified: row["last_modified"],
                pollIntervalSeconds: row["poll_interval_seconds"],
                fetchedAt: Date(timeIntervalSince1970: row["fetched_at"]),
                nextEligibleAt: Date(timeIntervalSince1970: row["next_eligible_at"]),
                rateLimitRemaining: row["rate_limit_remaining"],
                rateLimitResetAt: rateLimitReset.map(Date.init(timeIntervalSince1970:))
            )
        }
    }

    public func upsert(_ validator: HTTPValidatorRecord) async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO http_validators (
                        cache_key, scope_key, source_kind, request_fingerprint, etag, last_modified,
                        poll_interval_seconds, fetched_at, next_eligible_at, rate_limit_remaining, rate_limit_reset_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    validator.cacheKey,
                    validator.scopeKey,
                    validator.sourceKind.rawValue,
                    validator.requestFingerprint,
                    validator.etag,
                    validator.lastModified,
                    validator.pollIntervalSeconds,
                    validator.fetchedAt.timeIntervalSince1970,
                    validator.nextEligibleAt.timeIntervalSince1970,
                    validator.rateLimitRemaining,
                    validator.rateLimitResetAt?.timeIntervalSince1970,
                ]
            )
        }
    }

    public func invalidate(scope: WorkspaceScope, sourceKind: SourceKind) async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(
                sql: "DELETE FROM http_validators WHERE scope_key = ? AND source_kind = ?",
                arguments: [scope.scopeKey, sourceKind.rawValue]
            )
        }
    }

    public func purgeAll() async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM http_validators")
        }
    }

    // MARK: - Helpers

    private static func decodeEntity(_ row: Row, sources: Set<TaskSource>) -> TaskItem? {
        guard let canonicalID: String = row["canonical_id"],
              let repoOwner: String = row["repo_owner"],
              let repoName: String = row["repo_name"],
              let kindRaw: String = row["kind"],
              let kind = TaskKind(rawValue: kindRaw),
              let title: String = row["title"],
              let urlString: String = row["url"],
              let url = URL(string: urlString),
              let authorLogin: String = row["author_login"],
              let updatedAt: Double = row["updated_at"]
        else {
            return nil
        }
        let lastHuman: Double? = row["last_human_activity_at"]
        let copilotRaw: String? = row["copilot_state"]
        let prHealth: PRHealth? = (row["pr_health_json"] as String?)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(CodablePRHealth.self, from: $0) }?
            .toDomain()

        return TaskItem(
            canonicalID: TaskCanonicalID(canonicalID),
            repoOwner: repoOwner,
            repoName: repoName,
            kind: kind,
            number: row["number"],
            title: title,
            url: url,
            authorLogin: authorLogin,
            isAuthorBot: (row["is_author_bot"] as Int? ?? 0) != 0,
            sources: sources,
            isOpen: (row["is_open"] as Int? ?? 1) != 0,
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            lastHumanActivityAt: lastHuman.map(Date.init(timeIntervalSince1970:)),
            lastActivityByCurrentUser: (row["last_activity_by_current_user"] as Int? ?? 0) != 0,
            prHealth: prHealth,
            copilotState: copilotRaw.flatMap(CopilotSessionState.init(rawValue:)),
            linkedPRNumber: row["linked_pr_number"],
            linkedIssueNumber: row["linked_issue_number"],
            notificationThreadID: row["notification_thread_id"]
        )
    }
}

private struct CodablePRHealth: Codable {
    enum CodableChecks: Codable {
        case passing
        case failing(Int)
        case pending
        case unknown(String)
    }

    let isDraft: Bool
    let mergeable: String?
    let mergeableUnknown: String?
    let checks: CodableChecks
    let reviewDecision: String?
    let reviewUnknown: String?
    let unresolvedThreads: Bool?
    let unresolvedUnknown: String?
    let additions: Int?
    let deletions: Int?

    init(_ domain: PRHealth) {
        self.isDraft = domain.isDraft
        switch domain.mergeableState {
        case .known(let value):
            self.mergeable = value.rawValue
            self.mergeableUnknown = nil
        case .unknown(let reason):
            self.mergeable = nil
            self.mergeableUnknown = reason
        }
        switch domain.checksState {
        case .known(.passing): self.checks = .passing
        case .known(.failing(let count)): self.checks = .failing(count)
        case .known(.pending): self.checks = .pending
        case .unknown(let reason): self.checks = .unknown(reason)
        }
        switch domain.reviewDecision {
        case .known(let value):
            self.reviewDecision = value.rawValue
            self.reviewUnknown = nil
        case .unknown(let reason):
            self.reviewDecision = nil
            self.reviewUnknown = reason
        }
        switch domain.hasUnresolvedReviewThreads {
        case .known(let value):
            self.unresolvedThreads = value
            self.unresolvedUnknown = nil
        case .unknown(let reason):
            self.unresolvedThreads = nil
            self.unresolvedUnknown = reason
        }
        self.additions = domain.additions
        self.deletions = domain.deletions
    }

    func toDomain() -> PRHealth {
        let mergeableState: SignalAvailability<MergeableState> =
            mergeable.flatMap(MergeableState.init(rawValue:)).map { .known($0) }
            ?? .unknown(reason: mergeableUnknown ?? "unknown")
        let checksState: SignalAvailability<ChecksRollup> = switch checks {
        case .passing: .known(.passing)
        case .failing(let c): .known(.failing(count: c))
        case .pending: .known(.pending)
        case .unknown(let r): .unknown(reason: r)
        }
        let reviewState: SignalAvailability<ReviewDecision> =
            reviewDecision.flatMap(ReviewDecision.init(rawValue:)).map { .known($0) }
            ?? .unknown(reason: reviewUnknown ?? "unknown")
        let threadsState: SignalAvailability<Bool> =
            unresolvedThreads.map { .known($0) }
            ?? .unknown(reason: unresolvedUnknown ?? "unknown")
        return PRHealth(
            isDraft: isDraft,
            mergeableState: mergeableState,
            checksState: checksState,
            reviewDecision: reviewState,
            hasUnresolvedReviewThreads: threadsState,
            additions: additions,
            deletions: deletions
        )
    }
}
