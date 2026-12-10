package import Domain
package import Foundation
import GRDB

// MARK: - NodeCacheStore: normalized issue/PR nodes, slice membership, and the epic parent chain

extension GitHubCacheDatabase: NodeCacheStore {
    /// GitHub sub-issues support up to 8 levels total (at most 7 ancestors above any issue).
    private static let maxAncestorDepth = 7
    /// Stays under SQLite's bound-variable limit for `IN (...)` lists.
    private static let maxQueryBatch = 500

    package func applyDiscovery(
        accountLogin: String,
        scope: WorkspaceScope,
        sourceKind: SourceKind,
        members: [NodeMembership],
        syncMeta: SourceSyncMetadata
    ) async throws {
        assertNotMainThread()
        let scopeKey = scope.scopeKey
        let fetchedAt = syncMeta.attemptedAt.timeIntervalSince1970
        var mergedSources: [TaskCanonicalID: Set<TaskSource>] = [:]
        var latestIdentity: [TaskCanonicalID: NodeIdentity] = [:]
        for member in members {
            mergedSources[member.identity.canonicalID, default: []].formUnion(member.sources)
            latestIdentity[member.identity.canonicalID] = member.identity
        }
        let sourcesByID = mergedSources
        let identities = latestIdentity

        try await writer.write { db in
            let encoder = JSONEncoder()
            for identity in identities.values {
                try Self.upsertIdentity(db: db, identity: identity, accountLogin: accountLogin, fetchedAt: fetchedAt)
            }
            if !syncMeta.isTruncated {
                try db.execute(
                    sql: "DELETE FROM node_memberships WHERE scope_key = ? AND source_kind = ?",
                    arguments: [scopeKey, sourceKind.rawValue]
                )
                // Supersedes any per-source copies this slice left in the legacy table.
                try db.execute(
                    sql: "DELETE FROM cached_source_entities WHERE scope_key = ? AND source_kind = ?",
                    arguments: [scopeKey, sourceKind.rawValue]
                )
            }
            for (canonicalID, sources) in sourcesByID {
                let sourcesJSON =
                    (try? encoder.encode(Array(sources)))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                try db.execute(
                    sql: """
                            INSERT OR REPLACE INTO node_memberships
                                (scope_key, source_kind, canonical_id, sources_json, fetched_at)
                            VALUES (?, ?, ?, ?, ?)
                        """,
                    arguments: [scopeKey, sourceKind.rawValue, canonicalID.rawValue, sourcesJSON, fetchedAt]
                )
            }
            try Self.deleteUnreferencedNodes(db: db)
            try Self.recordSourceSyncState(db: db, scopeKey: scopeKey, sourceKind: sourceKind, syncMeta: syncMeta)
        }
    }

    package func upsertNodes(
        accountLogin: String,
        items: [TaskItem],
        nodeIDs: [TaskCanonicalID: String],
        tiers: Set<FieldTier>,
        at: Date
    ) async throws {
        assertNotMainThread()
        let fetchedAt = at.timeIntervalSince1970
        try await writer.write { db in
            for item in items {
                let identity = NodeIdentity(
                    canonicalID: item.canonicalID,
                    nodeID: nodeIDs[item.canonicalID],
                    repoOwner: item.repoOwner,
                    repoName: item.repoName,
                    kind: item.kind,
                    number: item.number,
                    isOpen: item.isOpen,
                    isDraft: item.prHealth?.isDraft ?? false,
                    updatedAt: item.updatedAt
                )
                try Self.upsertIdentity(db: db, identity: identity, accountLogin: accountLogin, fetchedAt: fetchedAt)
                if tiers.contains(.content) {
                    try Self.writeContent(db: db, item: item, fetchedAt: fetchedAt)
                }
                if tiers.contains(.volatile) {
                    try Self.writeVolatile(db: db, item: item, fetchedAt: fetchedAt)
                }
                if tiers.contains(.slowMetadata) {
                    try Self.writeSlowMetadata(db: db, item: item, fetchedAt: fetchedAt)
                }
            }
        }
    }

    package func nodeFetchStates(canonicalIDs: [TaskCanonicalID]) async throws -> [TaskCanonicalID: NodeFetchState] {
        assertNotMainThread()
        let ids = Array(Set(canonicalIDs.map(\.rawValue)))
        return try await writer.read { db in
            var states: [TaskCanonicalID: NodeFetchState] = [:]
            for start in stride(from: 0, to: ids.count, by: Self.maxQueryBatch) {
                let batch = Array(ids[start..<min(start + Self.maxQueryBatch, ids.count)])
                let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ", ")
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                            SELECT canonical_id, node_id, checks_state, updated_at, content_updated_at,
                                   identity_fetched_at, content_fetched_at, volatile_fetched_at,
                                   slow_metadata_fetched_at
                            FROM nodes WHERE canonical_id IN (\(placeholders))
                        """,
                    arguments: StatementArguments(batch)
                )
                for row in rows {
                    let id: String = row["canonical_id"]
                    var fetchedAt: [FieldTier: Date] = [:]
                    let columns: [(FieldTier, String)] = [
                        (.identity, "identity_fetched_at"),
                        (.content, "content_fetched_at"),
                        (.volatile, "volatile_fetched_at"),
                        (.slowMetadata, "slow_metadata_fetched_at"),
                    ]
                    for (tier, column) in columns {
                        if let epoch: Double = row[column] {
                            fetchedAt[tier] = Date(timeIntervalSince1970: epoch)
                        }
                    }
                    states[TaskCanonicalID(id)] = NodeFetchState(
                        updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
                        contentUpdatedAt: (row["content_updated_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
                        fetchedAt: fetchedAt,
                        nodeID: row["node_id"],
                        isChecksPending: (row["checks_state"] as String?)
                            == NodeColumnCoding.encodeChecks(.known(.pending)).state
                    )
                }
            }
            return states
        }
    }

    // MARK: - Writes

    static func upsertIdentity(
        db: Database,
        identity: NodeIdentity,
        accountLogin: String,
        fetchedAt: Double
    ) throws {
        if let nodeID = identity.nodeID {
            // A transferred or renamed item keeps its node ID under a new canonical ID; drop the stale row.
            try db.execute(
                sql: "DELETE FROM nodes WHERE node_id = ? AND canonical_id != ?",
                arguments: [nodeID, identity.canonicalID.rawValue]
            )
        }
        try db.execute(
            sql: """
                    INSERT INTO nodes (
                        canonical_id, node_id, account_login, repo_owner, repo_name, kind, number,
                        is_open, is_draft, updated_at, identity_fetched_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(canonical_id) DO UPDATE SET
                        node_id = COALESCE(excluded.node_id, nodes.node_id),
                        account_login = excluded.account_login,
                        repo_owner = excluded.repo_owner,
                        repo_name = excluded.repo_name,
                        kind = excluded.kind,
                        number = excluded.number,
                        is_open = excluded.is_open,
                        is_draft = excluded.is_draft,
                        updated_at = MAX(nodes.updated_at, excluded.updated_at),
                        identity_fetched_at = excluded.identity_fetched_at
                """,
            arguments: [
                identity.canonicalID.rawValue,
                identity.nodeID,
                accountLogin,
                identity.repoOwner,
                identity.repoName,
                identity.kind.rawValue,
                identity.number,
                identity.isOpen ? 1 : 0,
                identity.isDraft ? 1 : 0,
                identity.updatedAt.timeIntervalSince1970,
                fetchedAt,
            ]
        )
    }

    static func writeContent(db: Database, item: TaskItem, fetchedAt: Double) throws {
        let labels = item.workflow?.labels ?? item.issueMetadata?.labels ?? []
        try db.execute(
            sql: """
                    UPDATE nodes SET
                        title = ?, url = ?, author_login = ?, author_avatar_url = ?, is_author_bot = ?,
                        last_human_activity_at = ?, last_activity_by_current_user = ?, labels_json = ?,
                        additions = ?, deletions = ?, issue_type = ?,
                        content_updated_at = ?, content_fetched_at = ?
                    WHERE canonical_id = ?
                """,
            arguments: [
                item.title,
                item.url.absoluteString,
                item.authorLogin,
                item.authorAvatarURL?.absoluteString,
                item.isAuthorBot ? 1 : 0,
                item.lastHumanActivityAt?.timeIntervalSince1970,
                item.lastActivityByCurrentUser ? 1 : 0,
                NodeColumnCoding.encodeStrings(labels),
                item.prHealth?.additions,
                item.prHealth?.deletions,
                item.issueMetadata?.issueType,
                item.updatedAt.timeIntervalSince1970,
                fetchedAt,
                item.canonicalID.rawValue,
            ]
        )
    }

    static func writeVolatile(db: Database, item: TaskItem, fetchedAt: Double) throws {
        let health = item.prHealth
        let checks = health.map { NodeColumnCoding.encodeChecks($0.checksState) }
        try db.execute(
            sql: """
                    UPDATE nodes SET
                        review_decision = ?, checks_state = ?, checks_failing_count = ?, mergeable_state = ?,
                        unresolved_threads = ?, workflows_awaiting_approval = ?, open_blocker_count = ?,
                        volatile_fetched_at = ?
                    WHERE canonical_id = ?
                """,
            arguments: [
                health.map { NodeColumnCoding.encode($0.reviewDecision, \.rawValue) },
                checks?.state,
                checks?.failingCount,
                health.map { NodeColumnCoding.encode($0.mergeableState, \.rawValue) },
                health.map { NodeColumnCoding.encode($0.hasUnresolvedReviewThreads) { $0 ? "true" : "false" } },
                health?.workflowsAwaitingApprovalCount ?? 0,
                item.issueMetadata?.openBlockerCount ?? 0,
                fetchedAt,
                item.canonicalID.rawValue,
            ]
        )
    }

    static func writeSlowMetadata(db: Database, item: TaskItem, fetchedAt: Double) throws {
        try db.execute(
            sql: "UPDATE nodes SET project_statuses_json = ?, slow_metadata_fetched_at = ? WHERE canonical_id = ?",
            arguments: [
                NodeColumnCoding.encodeStrings(item.workflow?.projectStatuses ?? []),
                fetchedAt,
                item.canonicalID.rawValue,
            ]
        )
        guard item.kind == .issue else { return }
        try db.execute(
            sql: "DELETE FROM node_ancestors WHERE child_canonical_id = ?",
            arguments: [item.canonicalID.rawValue]
        )
        let chain = [item.canonicalID] + (item.issueMetadata?.ancestorIssueIDs ?? [])
        for (child, parent) in zip(chain, chain.dropFirst()) {
            try db.execute(
                sql: """
                        INSERT OR REPLACE INTO node_ancestors (child_canonical_id, parent_canonical_id, fetched_at)
                        VALUES (?, ?, ?)
                    """,
                arguments: [child.rawValue, parent.rawValue, fetchedAt]
            )
        }
    }

    /// Nodes in no slice are ghosts; parent links are kept while they're still reachable from a node.
    static func deleteUnreferencedNodes(db: Database) throws {
        try db.execute(
            sql: "DELETE FROM nodes WHERE canonical_id NOT IN (SELECT canonical_id FROM node_memberships)"
        )
        for _ in 0...maxAncestorDepth {
            try db.execute(
                sql: """
                        DELETE FROM node_ancestors
                        WHERE child_canonical_id NOT IN (SELECT canonical_id FROM nodes)
                          AND child_canonical_id NOT IN (SELECT parent_canonical_id FROM node_ancestors)
                    """
            )
            if db.changesCount == 0 { break }
        }
    }

    // MARK: - Reads

    /// Hydrated nodes with a membership in `scopeKey`, as task items carrying every member slice's sources.
    /// Nodes whose content tier was never fetched are skipped: they have no title or URL to show yet.
    static func loadNodeItems(db: Database, scopeKey: String, owner: String) throws -> [TaskItem] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                    SELECT n.*, m.sources_json AS membership_sources
                    FROM nodes n
                    JOIN node_memberships m ON m.canonical_id = n.canonical_id
                    WHERE m.scope_key = ? AND n.repo_owner = ? COLLATE NOCASE AND n.content_fetched_at IS NOT NULL
                """,
            arguments: [scopeKey, owner]
        )
        guard !rows.isEmpty else { return [] }

        var parents: [String: String] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT child_canonical_id, parent_canonical_id FROM node_ancestors") {
            parents[row["child_canonical_id"]] = row["parent_canonical_id"]
        }

        let decoder = JSONDecoder()
        var sourcesByID: [String: Set<TaskSource>] = [:]
        var rowByID: [String: Row] = [:]
        for row in rows {
            let id: String = row["canonical_id"]
            let sources =
                (row["membership_sources"] as String?)
                .flatMap { $0.data(using: .utf8) }
                .flatMap { try? decoder.decode([TaskSource].self, from: $0) } ?? []
            sourcesByID[id, default: []].formUnion(sources)
            rowByID[id] = row
        }
        return rowByID.compactMap { id, row in
            decodeNode(row, sources: sourcesByID[id] ?? [], ancestors: ancestorChain(of: id, parents: parents))
        }
    }

    private static func ancestorChain(of id: String, parents: [String: String]) -> [TaskCanonicalID] {
        var chain: [TaskCanonicalID] = []
        var seen: Set<String> = [id]
        var current = id
        while chain.count < maxAncestorDepth, let parent = parents[current], seen.insert(parent).inserted {
            chain.append(TaskCanonicalID(parent))
            current = parent
        }
        return chain
    }

    static func decodeNode(_ row: Row, sources: Set<TaskSource>, ancestors: [TaskCanonicalID]) -> TaskItem? {
        guard let canonicalID: String = row["canonical_id"],
            let kindRaw: String = row["kind"],
            let kind = TaskKind(rawValue: kindRaw),
            let title: String = row["title"],
            let url = (row["url"] as String?).flatMap(URL.init(string:)),
            let updatedAt: Double = row["updated_at"]
        else {
            return nil
        }
        let labels = NodeColumnCoding.decodeStrings(row["labels_json"])
        let projectStatuses = NodeColumnCoding.decodeStrings(row["project_statuses_json"])
        let prHealth: PRHealth? =
            kind == .pullRequest
            ? PRHealth(
                isDraft: (row["is_draft"] as Int? ?? 0) != 0,
                mergeableState: NodeColumnCoding.decode(row["mergeable_state"], MergeableState.init(rawValue:)),
                checksState: NodeColumnCoding.decodeChecks(
                    row["checks_state"], failingCount: row["checks_failing_count"]),
                reviewDecision: NodeColumnCoding.decode(row["review_decision"], ReviewDecision.init(rawValue:)),
                hasUnresolvedReviewThreads: NodeColumnCoding.decode(row["unresolved_threads"]) { $0 == "true" },
                additions: row["additions"],
                deletions: row["deletions"],
                workflowsAwaitingApprovalCount: row["workflows_awaiting_approval"] ?? 0
            ) : nil
        let issueMetadata: IssueMetadata? =
            kind == .issue
            ? IssueMetadata(
                labels: labels,
                issueType: row["issue_type"],
                ancestorIssueIDs: ancestors,
                openBlockerCount: row["open_blocker_count"] ?? 0
            ) : nil

        return TaskItem(
            canonicalID: TaskCanonicalID(canonicalID),
            repoOwner: row["repo_owner"],
            repoName: row["repo_name"],
            kind: kind,
            number: row["number"],
            title: title,
            url: url,
            authorLogin: row["author_login"] ?? "unknown",
            authorAvatarURL: (row["author_avatar_url"] as String?).flatMap(URL.init(string:)),
            isAuthorBot: (row["is_author_bot"] as Int? ?? 0) != 0,
            sources: sources,
            isOpen: (row["is_open"] as Int? ?? 1) != 0,
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            lastHumanActivityAt: (row["last_human_activity_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
            lastActivityByCurrentUser: (row["last_activity_by_current_user"] as Int? ?? 0) != 0,
            prHealth: prHealth,
            issueMetadata: issueMetadata,
            workflow: WorkflowMetadata(labels: labels, projectStatuses: projectStatuses)
        )
    }
}

/// Column encodings for `nodes`: `SignalAvailability` is stored as the known value's raw string or `?reason`.
enum NodeColumnCoding {
    /// Reason reported for tiers that were never fetched for a node.
    static let notFetchedReason = "not_fetched"

    static func encode<T>(_ value: SignalAvailability<T>, _ raw: (T) -> String) -> String {
        switch value {
        case .known(let known): raw(known)
        case .unknown(let reason): "?\(reason)"
        }
    }

    static func decode<T>(_ stored: String?, _ parse: (String) -> T?) -> SignalAvailability<T> {
        guard let stored else { return .unknown(reason: notFetchedReason) }
        if stored.hasPrefix("?") {
            return .unknown(reason: String(stored.dropFirst()))
        }
        return parse(stored).map { .known($0) } ?? .unknown(reason: stored)
    }

    static func encodeChecks(_ value: SignalAvailability<ChecksRollup>) -> (state: String, failingCount: Int?) {
        switch value {
        case .known(.passing): ("passing", nil)
        case .known(.pending): ("pending", nil)
        case .known(.failing(let count)): ("failing", count)
        case .unknown(let reason): ("?\(reason)", nil)
        }
    }

    static func decodeChecks(_ stored: String?, failingCount: Int?) -> SignalAvailability<ChecksRollup> {
        decode(stored) { raw -> ChecksRollup? in
            switch raw {
            case "passing": .passing
            case "pending": .pending
            case "failing": .failing(count: failingCount ?? 1)
            default: nil
            }
        }
    }

    static func encodeStrings(_ values: [String]) -> String {
        (try? JSONEncoder().encode(values)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static func decodeStrings(_ stored: String?) -> [String] {
        stored.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }
}

// MARK: - Write-through patches on nodes

extension GitHubCacheDatabase {
    /// Applies an optimistic patch to `nodes` / `node_memberships` (the legacy table is patched separately for
    /// notification and Copilot observations). Bumping `updated_at` also marks the content stale for the next sync.
    static func applyNodePatch(db: Database, patch: CacheMutationPatch) throws {
        switch patch {
        case .markNotificationDone:
            return
        case .setOpenState(let canonicalID, let isOpen, let updatedAt):
            try db.execute(
                sql: "UPDATE nodes SET is_open = ?, updated_at = MAX(updated_at, ?) WHERE canonical_id = ?",
                arguments: [isOpen ? 1 : 0, updatedAt.timeIntervalSince1970, canonicalID.rawValue]
            )
        case .markReviewed(let canonicalID, let scope, let decision, let updatedAt):
            try db.execute(
                sql: "DELETE FROM node_memberships WHERE scope_key = ? AND source_kind = ? AND canonical_id = ?",
                arguments: [scope.scopeKey, SourceKind.reviewRequested.rawValue, canonicalID.rawValue]
            )
            try db.execute(
                sql: "UPDATE nodes SET review_decision = ?, updated_at = MAX(updated_at, ?) WHERE canonical_id = ?",
                arguments: [decision.rawValue, updatedAt.timeIntervalSince1970, canonicalID.rawValue]
            )
            try deleteUnreferencedNodes(db: db)
        case .markWorkflowsApproved(let canonicalID, let updatedAt):
            try db.execute(
                sql: """
                        UPDATE nodes SET
                            workflows_awaiting_approval = 0,
                            checks_state = CASE WHEN checks_state = 'failing' THEN checks_state ELSE 'pending' END,
                            updated_at = MAX(updated_at, ?)
                        WHERE canonical_id = ?
                    """,
                arguments: [updatedAt.timeIntervalSince1970, canonicalID.rawValue]
            )
        case .recordCommented(let canonicalID, let updatedAt):
            try db.execute(
                sql: """
                        UPDATE nodes SET last_activity_by_current_user = 1, updated_at = MAX(updated_at, ?)
                        WHERE canonical_id = ?
                    """,
                arguments: [updatedAt.timeIntervalSince1970, canonicalID.rawValue]
            )
        case .recordCopilotAssigned:
            // Adds a Copilot observation to the legacy table; see `applyOptimisticPatch`.
            return
        }
    }

    /// The cached node for `canonicalID` as a task item without sources, if its content was ever fetched.
    static func loadNodeItem(db: Database, canonicalID: TaskCanonicalID) throws -> (
        item: TaskItem, accountLogin: String
    )? {
        guard
            let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM nodes WHERE canonical_id = ? AND content_fetched_at IS NOT NULL",
                arguments: [canonicalID.rawValue]
            ),
            let item = decodeNode(row, sources: [], ancestors: [])
        else { return nil }
        return (item, row["account_login"])
    }

    /// Event Streams single-PR refresh: updates every tier of an already-cached node (never creates one, so a PR
    /// outside every slice doesn't reappear).
    static func updateNode(db: Database, with item: TaskItem, fetchedAt: Double) throws {
        guard
            let accountLogin = try String.fetchOne(
                db, sql: "SELECT account_login FROM nodes WHERE canonical_id = ?",
                arguments: [item.canonicalID.rawValue])
        else { return }
        let identity = NodeIdentity(
            canonicalID: item.canonicalID,
            nodeID: nil,
            repoOwner: item.repoOwner,
            repoName: item.repoName,
            kind: item.kind,
            number: item.number,
            isOpen: item.isOpen,
            isDraft: item.prHealth?.isDraft ?? false,
            updatedAt: item.updatedAt
        )
        try upsertIdentity(db: db, identity: identity, accountLogin: accountLogin, fetchedAt: fetchedAt)
        try writeContent(db: db, item: item, fetchedAt: fetchedAt)
        try writeVolatile(db: db, item: item, fetchedAt: fetchedAt)
    }
}
