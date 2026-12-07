package import Domain
package import Foundation
import GRDB

// MARK: - GitHubCacheStore: task snapshots, per-source sync, and optimistic write-through patches

extension GitHubCacheDatabase {
    package func loadWorkspaceSnapshot(scope: WorkspaceScope) async throws -> WorkspaceCacheSnapshot {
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
                    let decoded = try? decoder.decode(TaskSource.self, from: data)
                {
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
                let issueMetadataJSON: String? = item.issueMetadata.flatMap { metadata in
                    try? String(data: encoder.encode(CodableIssueMetadata(metadata)), encoding: .utf8)
                }
                let workflowJSON: String? = item.workflow.flatMap { workflow in
                    try? String(data: encoder.encode(CodableWorkflowMetadata(workflow)), encoding: .utf8)
                }
                try db.execute(
                    sql: """
                            INSERT INTO cached_entities (
                                canonical_id, account_login, repo_owner, repo_name, kind, number, title, url,
                                author_login, author_avatar_url, is_author_bot, is_open, updated_at, last_human_activity_at,
                                last_activity_by_current_user, pr_health_json, issue_metadata_json, workflow_json, copilot_state,
                                linked_pr_number, linked_issue_number, notification_thread_id, fetched_at
                            )
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            ON CONFLICT(canonical_id) DO UPDATE SET
                                account_login = excluded.account_login,
                                title = excluded.title,
                                url = excluded.url,
                                author_login = CASE
                                    WHEN excluded.author_login NOT IN ('github', 'unknown') THEN excluded.author_login
                                    ELSE cached_entities.author_login
                                END,
                                author_avatar_url = COALESCE(excluded.author_avatar_url, cached_entities.author_avatar_url),
                                is_open = excluded.is_open,
                                updated_at = MAX(cached_entities.updated_at, excluded.updated_at),
                                last_human_activity_at = COALESCE(excluded.last_human_activity_at, cached_entities.last_human_activity_at),
                                last_activity_by_current_user = excluded.last_activity_by_current_user,
                                pr_health_json = COALESCE(excluded.pr_health_json, cached_entities.pr_health_json),
                                issue_metadata_json = COALESCE(excluded.issue_metadata_json, cached_entities.issue_metadata_json),
                                workflow_json = COALESCE(excluded.workflow_json, cached_entities.workflow_json),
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
                        item.authorAvatarURL?.absoluteString,
                        item.isAuthorBot ? 1 : 0,
                        item.isOpen ? 1 : 0,
                        item.updatedAt.timeIntervalSince1970,
                        item.lastHumanActivityAt?.timeIntervalSince1970,
                        item.lastActivityByCurrentUser ? 1 : 0,
                        prHealthJSON,
                        issueMetadataJSON,
                        workflowJSON,
                        item.copilotState?.rawValue,
                        item.linkedPRNumber,
                        item.linkedIssueNumber,
                        item.notificationThreadID,
                        nowEpoch,
                    ]
                )

                for source in item.sources {
                    if let payloadData = try? encoder.encode(source),
                        let payload = String(data: payloadData, encoding: .utf8)
                    {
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
                try db.execute(
                    sql: """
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

    package func applyOptimisticPatch(_ patch: CacheMutationPatch) async throws {
        assertNotMainThread()
        try await writer.write { db in
            switch patch {
            case .markNotificationDone(let canonicalID, let scope):
                try db.execute(
                    sql: "DELETE FROM entity_sources WHERE canonical_id = ? AND scope_key = ? AND source_kind = ?",
                    arguments: [canonicalID.rawValue, scope.scopeKey, SourceKind.notifications.rawValue]
                )
                try db.execute(
                    sql: "UPDATE cached_entities SET notification_thread_id = NULL WHERE canonical_id = ?",
                    arguments: [canonicalID.rawValue]
                )
                try db.execute(
                    sql: """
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
                    let existing = try? JSONDecoder().decode(CodablePRHealth.self, from: data)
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
                    let patchedJSON = (try? JSONEncoder().encode(CodablePRHealth(patched))).flatMap {
                        String(data: $0, encoding: .utf8)
                    }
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

            case .markWorkflowsApproved(let canonicalID, let updatedAt):
                if let existingJSON: String = try String.fetchOne(
                    db,
                    sql: "SELECT pr_health_json FROM cached_entities WHERE canonical_id = ?",
                    arguments: [canonicalID.rawValue]
                ),
                    let data = existingJSON.data(using: .utf8),
                    let existing = try? JSONDecoder().decode(CodablePRHealth.self, from: data)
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
                    let patchedJSON = (try? JSONEncoder().encode(CodablePRHealth(patched))).flatMap {
                        String(data: $0, encoding: .utf8)
                    }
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
                    let payload = String(data: data, encoding: .utf8)
                {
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

    package func recordSourceNotModified(scope: WorkspaceScope, sourceKind: SourceKind, at: Date) async throws {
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

    package func recordSourceFailure(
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
}
