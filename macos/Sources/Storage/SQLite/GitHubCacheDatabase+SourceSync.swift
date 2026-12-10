package import Domain
package import Foundation
import GRDB

// MARK: - GitHubCacheStore: per-source task snapshots, atomic slice sync, and optimistic write-through patches

extension GitHubCacheDatabase {
    private static let deduplicator = TaskDeduplicator()

    package func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot {
        assertNotMainThread()
        let owner = scope.ownerLogin
        let scopeKey = scope.scopeKey
        return try await writer.read { db in
            let entityRows = try Row.fetchAll(
                db,
                sql: """
                        SELECT * FROM cached_source_entities
                        WHERE scope_key = ? AND repo_owner = ? COLLATE NOCASE
                        ORDER BY updated_at DESC
                    """,
                arguments: [scopeKey, owner]
            )
            let rawItems = entityRows.compactMap(Self.decodeEntity)
            // Normalized nodes and per-source observations (notifications, Copilot) merge through the same engine.
            let nodeItems = try Self.loadNodeItems(db: db, scopeKey: scopeKey, owner: owner)
            let items = Self.deduplicator.deduplicate(rawItems + nodeItems)

            let syncRows = try Row.fetchAll(
                db,
                sql: """
                        SELECT source_kind, status, last_success_at, error_message, action_url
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
                    let actionURL = (row["action_url"] as String?).flatMap(URL.init(string:))
                    warnings.append(
                        PartialWarning(id: "\(scopeKey):\(source)", source: source, message: msg, actionURL: actionURL))
                }
            }
            return WorkspaceCacheSnapshot(
                items: items,
                partialWarnings: warnings,
                lastUpdated: latestSuccess.map(Date.init(timeIntervalSince1970:))
            )
        }
    }

    package func applySourceSync(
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
        // Collapse intra-slice duplicates (e.g., two Copilot sessions linked to one PR) via the single Domain engine.
        let deduplicatedItems = Self.deduplicator.deduplicate(items)

        try await writer.write { db in
            // 1. Replace this source slice atomically when pagination completed without truncation.
            //    Other source slices for the same entity remain untouched; cross-source merging happens on read.
            if !syncMeta.isTruncated {
                try db.execute(
                    sql: "DELETE FROM cached_source_entities WHERE scope_key = ? AND source_kind = ?",
                    arguments: [scopeKey, sourceKind.rawValue]
                )
            }

            // 2. Upsert this source slice's normalized entities.
            for item in deduplicatedItems {
                try Self.upsertSourceEntity(
                    db: db,
                    scopeKey: scopeKey,
                    sourceKind: sourceKind,
                    accountLogin: accountLogin,
                    item: item,
                    fetchedAtEpoch: nowEpoch,
                    encoder: encoder
                )
            }

            // 3. Record source sync state.
            try Self.recordSourceSyncState(db: db, scopeKey: scopeKey, sourceKind: sourceKind, syncMeta: syncMeta)
        }
    }

    static func recordSourceSyncState(
        db: Database,
        scopeKey: String,
        sourceKind: SourceKind,
        syncMeta: SourceSyncMetadata
    ) throws {
        try db.execute(
            sql: """
                    INSERT INTO source_sync_state (
                        scope_key, source_kind, status, last_attempt_at, last_success_at,
                        next_retry_at, http_status, error_message, action_url, pages_fetched, is_truncated
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?)
                    ON CONFLICT(scope_key, source_kind) DO UPDATE SET
                        status = excluded.status,
                        last_attempt_at = excluded.last_attempt_at,
                        last_success_at = COALESCE(excluded.last_success_at, source_sync_state.last_success_at),
                        next_retry_at = excluded.next_retry_at,
                        http_status = excluded.http_status,
                        error_message = excluded.error_message,
                        action_url = NULL,
                        pages_fetched = excluded.pages_fetched,
                        is_truncated = excluded.is_truncated
                """,
            arguments: [
                scopeKey,
                sourceKind.rawValue,
                syncMeta.status.rawValue,
                syncMeta.attemptedAt.timeIntervalSince1970,
                (syncMeta.succeededAt ?? syncMeta.attemptedAt).timeIntervalSince1970,
                syncMeta.nextRetryAt?.timeIntervalSince1970,
                syncMeta.httpStatus,
                syncMeta.errorMessage.map(SecretRedactor.redact),
                syncMeta.pagesFetched,
                syncMeta.isTruncated ? 1 : 0,
            ]
        )
    }

    package func updateCachedPullRequest(_ item: TaskItem, scope: WorkspaceScope, fetchedAt: Date) async throws {
        assertNotMainThread()
        let encoder = JSONEncoder()
        let prHealthJSON: String? = item.prHealth.flatMap { health in
            try? String(data: encoder.encode(CodablePRHealth(health)), encoding: .utf8)
        }
        let workflowJSON: String? = item.workflow.flatMap { workflow in
            try? String(data: encoder.encode(CodableWorkflowMetadata(workflow)), encoding: .utf8)
        }
        try await writer.write { db in
            try Self.updateNode(db: db, with: item, fetchedAt: fetchedAt.timeIntervalSince1970)
            let match = Self.entityMatchFilter(for: item.canonicalID)
            // Update every slice row for this PR in `scope` while preserving `sources_json`,
            // `copilot_state`, `notification_thread_id`, and `source_sync_state`.
            try db.execute(
                sql: """
                        UPDATE cached_source_entities
                        SET title = ?,
                            is_open = ?,
                            updated_at = ?,
                            last_human_activity_at = ?,
                            last_activity_by_current_user = ?,
                            pr_health_json = COALESCE(?, pr_health_json),
                            workflow_json = COALESCE(?, workflow_json),
                            author_avatar_url = COALESCE(?, author_avatar_url),
                            fetched_at = ?
                        WHERE scope_key = ? AND \(match.sql)
                    """,
                arguments: StatementArguments(
                    [
                        item.title,
                        item.isOpen ? 1 : 0,
                        item.updatedAt.timeIntervalSince1970,
                        item.lastHumanActivityAt?.timeIntervalSince1970,
                        item.lastActivityByCurrentUser ? 1 : 0,
                        prHealthJSON,
                        workflowJSON,
                        item.authorAvatarURL?.absoluteString,
                        fetchedAt.timeIntervalSince1970,
                        scope.scopeKey,
                    ] + match.arguments
                )
            )
        }
    }

    package func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws {
        assertNotMainThread()
        try await writer.write { db in
            try Self.applyNodePatch(db: db, patch: patch)
            switch patch {
            case .markNotificationDone(let canonicalID, let scope):
                let match = Self.entityMatchFilter(for: canonicalID)
                try db.execute(
                    sql: """
                            DELETE FROM cached_source_entities
                            WHERE scope_key = ? AND source_kind = ? AND \(match.sql)
                        """,
                    arguments: StatementArguments(
                        [scope.scopeKey, SourceKind.notifications.rawValue] + match.arguments)
                )
                try db.execute(
                    sql: """
                            UPDATE cached_source_entities
                            SET notification_thread_id = NULL
                            WHERE scope_key = ? AND \(match.sql)
                        """,
                    arguments: StatementArguments([scope.scopeKey] + match.arguments)
                )

            case .setOpenState(let canonicalID, let isOpen, let updatedAt):
                let match = Self.entityMatchFilter(for: canonicalID)
                try db.execute(
                    sql: """
                            UPDATE cached_source_entities
                            SET is_open = ?, updated_at = ?
                            WHERE \(match.sql)
                        """,
                    arguments: StatementArguments(
                        [isOpen ? 1 : 0, updatedAt.timeIntervalSince1970] + match.arguments)
                )

            case .markReviewed(let canonicalID, let scope, let decision, let updatedAt):
                let match = Self.entityMatchFilter(for: canonicalID)
                try db.execute(
                    sql: """
                            DELETE FROM cached_source_entities
                            WHERE scope_key = ? AND source_kind = ? AND \(match.sql)
                        """,
                    arguments: StatementArguments(
                        [scope.scopeKey, SourceKind.reviewRequested.rawValue] + match.arguments)
                )
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                            SELECT scope_key, source_kind, canonical_id, pr_health_json
                            FROM cached_source_entities
                            WHERE scope_key = ? AND \(match.sql)
                        """,
                    arguments: StatementArguments([scope.scopeKey] + match.arguments)
                )
                let decoder = JSONDecoder()
                let encoder = JSONEncoder()
                for row in rows {
                    guard let rowScope: String = row["scope_key"],
                        let rowKind: String = row["source_kind"],
                        let rowID: String = row["canonical_id"]
                    else { continue }
                    if let existingJSON: String = row["pr_health_json"],
                        let data = existingJSON.data(using: .utf8),
                        let existing = try? decoder.decode(CodablePRHealth.self, from: data)
                    {
                        let existingDomain = existing.toDomain()
                        let patched = PRHealth(
                            isDraft: existingDomain.isDraft,
                            mergeableState: existingDomain.mergeableState,
                            checksState: existingDomain.checksState,
                            reviewDecision: .known(decision),
                            hasUnresolvedReviewThreads: existingDomain.hasUnresolvedReviewThreads,
                            additions: existingDomain.additions,
                            deletions: existingDomain.deletions,
                            workflowsAwaitingApprovalCount: existingDomain.workflowsAwaitingApprovalCount
                        )
                        let patchedJSON = (try? encoder.encode(CodablePRHealth(patched))).flatMap {
                            String(data: $0, encoding: .utf8)
                        }
                        try db.execute(
                            sql: """
                                    UPDATE cached_source_entities
                                    SET pr_health_json = ?, updated_at = ?
                                    WHERE scope_key = ? AND source_kind = ? AND canonical_id = ?
                                """,
                            arguments: [patchedJSON, updatedAt.timeIntervalSince1970, rowScope, rowKind, rowID]
                        )
                    } else {
                        try db.execute(
                            sql: """
                                    UPDATE cached_source_entities
                                    SET updated_at = ?
                                    WHERE scope_key = ? AND source_kind = ? AND canonical_id = ?
                                """,
                            arguments: [updatedAt.timeIntervalSince1970, rowScope, rowKind, rowID]
                        )
                    }
                }

            case .markWorkflowsApproved(let canonicalID, let updatedAt):
                let match = Self.entityMatchFilter(for: canonicalID)
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                            SELECT scope_key, source_kind, canonical_id, pr_health_json
                            FROM cached_source_entities
                            WHERE \(match.sql)
                        """,
                    arguments: StatementArguments(match.arguments)
                )
                let decoder = JSONDecoder()
                let encoder = JSONEncoder()
                for row in rows {
                    guard let rowScope: String = row["scope_key"],
                        let rowKind: String = row["source_kind"],
                        let rowID: String = row["canonical_id"]
                    else { continue }
                    if let existingJSON: String = row["pr_health_json"],
                        let data = existingJSON.data(using: .utf8),
                        let existing = try? decoder.decode(CodablePRHealth.self, from: data)
                    {
                        let existingDomain = existing.toDomain()
                        let updatedChecks: SignalAvailability<ChecksRollup> =
                            if case .known(.failing) = existingDomain.checksState {
                                existingDomain.checksState
                            } else {
                                .known(.pending)
                            }
                        let patched = PRHealth(
                            isDraft: existingDomain.isDraft,
                            mergeableState: existingDomain.mergeableState,
                            checksState: updatedChecks,
                            reviewDecision: existingDomain.reviewDecision,
                            hasUnresolvedReviewThreads: existingDomain.hasUnresolvedReviewThreads,
                            additions: existingDomain.additions,
                            deletions: existingDomain.deletions,
                            workflowsAwaitingApprovalCount: 0
                        )
                        let patchedJSON = (try? encoder.encode(CodablePRHealth(patched))).flatMap {
                            String(data: $0, encoding: .utf8)
                        }
                        try db.execute(
                            sql: """
                                    UPDATE cached_source_entities
                                    SET pr_health_json = ?, updated_at = ?
                                    WHERE scope_key = ? AND source_kind = ? AND canonical_id = ?
                                """,
                            arguments: [patchedJSON, updatedAt.timeIntervalSince1970, rowScope, rowKind, rowID]
                        )
                    } else {
                        try db.execute(
                            sql: """
                                    UPDATE cached_source_entities
                                    SET updated_at = ?
                                    WHERE scope_key = ? AND source_kind = ? AND canonical_id = ?
                                """,
                            arguments: [updatedAt.timeIntervalSince1970, rowScope, rowKind, rowID]
                        )
                    }
                }

            case .recordCommented(let canonicalID, let updatedAt):
                let match = Self.entityMatchFilter(for: canonicalID)
                try db.execute(
                    sql: """
                            UPDATE cached_source_entities
                            SET last_activity_by_current_user = 1, updated_at = ?
                            WHERE \(match.sql)
                        """,
                    arguments: StatementArguments([updatedAt.timeIntervalSince1970] + match.arguments)
                )

            case .recordCopilotAssigned(let canonicalID, let scope, let taskID, let updatedAt):
                let match = Self.entityMatchFilter(for: canonicalID)
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                            SELECT * FROM cached_source_entities
                            WHERE scope_key = ? AND \(match.sql)
                        """,
                    arguments: StatementArguments([scope.scopeKey] + match.arguments)
                )
                let existing: TaskItem
                let accountLogin: String
                if let legacy = Self.deduplicator.deduplicate(rows.compactMap(Self.decodeEntity)).first,
                    let legacyLogin: String = rows.first?["account_login"]
                {
                    existing = legacy
                    accountLogin = legacyLogin
                } else if let node = try Self.loadNodeItem(db: db, canonicalID: canonicalID) {
                    existing = node.item
                    accountLogin = node.accountLogin
                } else {
                    return
                }
                let optimisticCopilotItem = TaskItem(
                    canonicalID: existing.canonicalID,
                    repoOwner: existing.repoOwner,
                    repoName: existing.repoName,
                    kind: existing.kind,
                    number: existing.number,
                    title: existing.title,
                    url: existing.url,
                    authorLogin: existing.authorLogin,
                    authorAvatarURL: existing.authorAvatarURL,
                    isAuthorBot: existing.isAuthorBot,
                    sources: [.copilotAgentTask(taskID: taskID)],
                    isOpen: existing.isOpen,
                    updatedAt: updatedAt,
                    lastHumanActivityAt: existing.lastHumanActivityAt,
                    lastActivityByCurrentUser: existing.lastActivityByCurrentUser,
                    prHealth: nil,
                    issueMetadata: nil,
                    workflow: nil,
                    copilotState: .queued,
                    linkedPRNumber: existing.linkedPRNumber,
                    notificationThreadID: nil
                )
                try Self.upsertSourceEntity(
                    db: db,
                    scopeKey: scope.scopeKey,
                    sourceKind: .copilotTasks,
                    accountLogin: accountLogin,
                    item: optimisticCopilotItem,
                    fetchedAtEpoch: updatedAt.timeIntervalSince1970,
                    encoder: JSONEncoder()
                )
            }
        }
    }

    private static func upsertSourceEntity(
        db: Database,
        scopeKey: String,
        sourceKind: SourceKind,
        accountLogin: String,
        item: TaskItem,
        fetchedAtEpoch: Double,
        encoder: JSONEncoder
    ) throws {
        let sourcesJSON =
            (try? encoder.encode(Array(item.sources))).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let prHealthJSON: String? = item.prHealth.flatMap { health in
            try? String(data: encoder.encode(CodablePRHealth(health)), encoding: .utf8)
        }
        let issueMetadataJSON: String? = item.issueMetadata.flatMap { metadata in
            try? String(data: encoder.encode(CodableIssueMetadata(metadata)), encoding: .utf8)
        }
        let workflowJSON: String? = item.workflow.flatMap { workflow in
            try? String(data: encoder.encode(CodableWorkflowMetadata(workflow)), encoding: .utf8)
        }
        try db.execute(
            sql: """
                    INSERT OR REPLACE INTO cached_source_entities (
                        scope_key, source_kind, canonical_id, account_login, repo_owner, repo_name, kind, number,
                        title, url, author_login, author_avatar_url, is_author_bot, sources_json, is_open,
                        updated_at, last_human_activity_at, last_activity_by_current_user, pr_health_json,
                        issue_metadata_json, workflow_json, copilot_state, linked_pr_number, linked_issue_number,
                        notification_thread_id, fetched_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                scopeKey,
                sourceKind.rawValue,
                item.canonicalID.rawValue,
                accountLogin,
                item.repoOwner,
                item.repoName,
                item.kind.rawValue,
                item.number,
                item.title,
                item.url.absoluteString,
                item.authorLogin,
                item.authorAvatarURL?.absoluteString,
                item.isAuthorBot ? 1 : 0,
                sourcesJSON,
                item.isOpen ? 1 : 0,
                item.updatedAt.timeIntervalSince1970,
                item.lastHumanActivityAt?.timeIntervalSince1970,
                item.lastActivityByCurrentUser ? 1 : 0,
                prHealthJSON,
                issueMetadataJSON,
                workflowJSON,
                item.copilotState?.rawValue,
                item.linkedPRNumber,
                nil as Int?,
                item.notificationThreadID,
                fetchedAtEpoch,
            ]
        )
    }

    private static func entityMatchFilter(
        for canonicalID: TaskCanonicalID
    ) -> (sql: String, arguments: [any DatabaseValueConvertible]) {
        if let repoItem = parseRepoItemKey(from: canonicalID) {
            return (
                "(canonical_id = ? OR (repo_owner = ? COLLATE NOCASE AND repo_name = ? COLLATE NOCASE AND (number = ? OR linked_pr_number = ?)))",
                [canonicalID.rawValue, repoItem.owner, repoItem.repo, repoItem.number, repoItem.number]
            )
        }
        return ("canonical_id = ?", [canonicalID.rawValue])
    }

    private static func parseRepoItemKey(from canonicalID: TaskCanonicalID) -> (
        owner: String, repo: String, number: Int
    )? {
        let raw = canonicalID.rawValue
        let remainder: Substring
        if raw.hasPrefix("pr:") {
            remainder = raw.dropFirst("pr:".count)
        } else if raw.hasPrefix("issue:") {
            remainder = raw.dropFirst("issue:".count)
        } else {
            return nil
        }
        guard let hashIndex = remainder.lastIndex(of: "#"),
            let number = Int(remainder[remainder.index(after: hashIndex)...])
        else {
            return nil
        }
        let repoPath = remainder[..<hashIndex]
        let parts = repoPath.split(separator: "/", maxSplits: 1)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        return (String(parts[0]), String(parts[1]), number)
    }

    package func recordSourceNotModified(scope: WorkspaceScope, sourceKind: SourceKind, at: Date) async throws {
        assertNotMainThread()
        let epoch = at.timeIntervalSince1970
        try await writer.write { db in
            try db.execute(
                sql: """
                        INSERT INTO source_sync_state (
                            scope_key, source_kind, status, last_attempt_at, last_success_at,
                            next_retry_at, http_status, error_message, action_url, pages_fetched, is_truncated
                        )
                        VALUES (?, ?, 'ok', ?, ?, NULL, 304, NULL, NULL, 0, 0)
                        ON CONFLICT(scope_key, source_kind) DO UPDATE SET
                            status = 'ok',
                            last_attempt_at = excluded.last_attempt_at,
                            last_success_at = excluded.last_success_at,
                            next_retry_at = NULL,
                            http_status = 304,
                            error_message = NULL,
                            action_url = NULL
                    """,
                arguments: [scope.scopeKey, sourceKind.rawValue, epoch, epoch]
            )
        }
    }

    package func recordSourceFailure(
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        status: SourceSyncStatus,
        httpStatus: Int?,
        message: String,
        nextRetryAt: Date?,
        actionURL: URL?,
        at: Date
    ) async throws {
        assertNotMainThread()
        let redacted = SecretRedactor.redact(message)
        try await writer.write { db in
            try db.execute(
                sql: """
                        INSERT INTO source_sync_state (
                            scope_key, source_kind, status, last_attempt_at, last_success_at,
                            next_retry_at, http_status, error_message, action_url, pages_fetched, is_truncated
                        )
                        VALUES (?, ?, ?, ?, NULL, ?, ?, ?, ?, 0, 0)
                        ON CONFLICT(scope_key, source_kind) DO UPDATE SET
                            status = excluded.status,
                            last_attempt_at = excluded.last_attempt_at,
                            next_retry_at = excluded.next_retry_at,
                            http_status = excluded.http_status,
                            error_message = excluded.error_message,
                            action_url = excluded.action_url
                    """,
                arguments: [
                    scope.scopeKey,
                    sourceKind.rawValue,
                    status.rawValue,
                    at.timeIntervalSince1970,
                    nextRetryAt?.timeIntervalSince1970,
                    httpStatus,
                    redacted,
                    actionURL?.absoluteString,
                ]
            )
        }
    }

    package func clearSourceFailure(scope: WorkspaceScope, sourceKind: SourceKind, at: Date?) async throws {
        assertNotMainThread()
        try await writer.write { db in
            if let at {
                let epoch = at.timeIntervalSince1970
                try db.execute(
                    sql: """
                            UPDATE source_sync_state
                            SET status = 'ok',
                                last_attempt_at = ?,
                                last_success_at = ?,
                                next_retry_at = NULL,
                                http_status = 200,
                                error_message = NULL,
                                action_url = NULL
                            WHERE scope_key = ? AND source_kind = ?
                        """,
                    arguments: [epoch, epoch, scope.scopeKey, sourceKind.rawValue]
                )
            } else {
                try db.execute(
                    sql: """
                            UPDATE source_sync_state
                            SET status = 'ok',
                                next_retry_at = NULL,
                                error_message = NULL,
                                action_url = NULL
                            WHERE scope_key = ? AND source_kind = ?
                        """,
                    arguments: [scope.scopeKey, sourceKind.rawValue]
                )
            }
        }
    }

    package func clearTransientSourceRetries(scope: WorkspaceScope) async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(
                sql: """
                        UPDATE source_sync_state
                        SET next_retry_at = NULL
                        WHERE scope_key = ? AND status = ?
                    """,
                arguments: [scope.scopeKey, SourceSyncStatus.error.rawValue]
            )
        }
    }

    package func sourceNextRetryDates(scope: WorkspaceScope) async throws -> [SourceKind: Date] {
        assertNotMainThread()
        let scopeKey = scope.scopeKey
        return try await writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                        SELECT source_kind, next_retry_at
                        FROM source_sync_state
                        WHERE scope_key = ? AND next_retry_at IS NOT NULL
                    """,
                arguments: [scopeKey]
            )
            var result: [SourceKind: Date] = [:]
            for row in rows {
                guard let rawKind: String = row["source_kind"],
                    let kind = SourceKind(rawValue: rawKind),
                    let ts: Double = row["next_retry_at"]
                else { continue }
                result[kind] = Date(timeIntervalSince1970: ts)
            }
            return result
        }
    }
}
