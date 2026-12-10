package import Domain
package import Foundation
import GRDB

// MARK: - GitHubCacheStore: workspaces, repo capabilities, delegation pickers, and purge

extension GitHubCacheDatabase {
    package func saveWorkspaces(_ workspaces: [WorkspaceSummary], syncedAt: Date) async throws {
        assertNotMainThread()
        let epoch = syncedAt.timeIntervalSince1970
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM workspaces")
            for ws in workspaces {
                let kind: String =
                    switch ws.scope {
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

    package func loadWorkspaces() async throws -> [WorkspaceSummary] {
        assertNotMainThread()
        return try await writer.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT * FROM workspaces ORDER BY kind DESC, login COLLATE NOCASE ASC")
            return rows.compactMap { row in
                guard let kind: String = row["kind"],
                    let login: String = row["login"]
                else { return nil }
                let scope: WorkspaceScope =
                    (kind == "personal") ? .personal(ownerLogin: login) : .organization(login: login)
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

    package func updateWorkspaceSSOStatus(scope: WorkspaceScope, status: WorkspaceSSOStatus) async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(
                sql: "UPDATE workspaces SET sso_status = ? WHERE scope_key = ?",
                arguments: [status.rawValue, scope.scopeKey]
            )
        }
    }

    package func loadRepoCapability(repoFullName: String, now: Date) async throws -> RepoCapability? {
        assertNotMainThread()
        let key = repoFullName.lowercased()
        let nowEpoch = now.timeIntervalSince1970
        return try await writer.read { db in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM repo_capabilities WHERE repo_full_name = ? AND expires_at > ?",
                    arguments: [key, nowEpoch]
                )
            else {
                return nil
            }
            let decoder = JSONDecoder()
            let agents: [String] =
                (row["custom_agents_json"] as String?)
                .flatMap { $0.data(using: .utf8) }
                .flatMap { try? decoder.decode([String].self, from: $0) } ?? []
            let branchesExpiresAt: Double? = row["branches_expires_at"]
            let branches: [String]
            if let exp = branchesExpiresAt, exp > nowEpoch {
                branches =
                    (row["branches_json"] as String?)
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

    package func saveRepoCapability(_ capability: RepoCapability, checkedAt: Date, expiresAt: Date) async throws {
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

    package func saveRepoBranches(repoFullName: String, branches: [String], expiresAt: Date) async throws {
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

    package func loadRepoBranches(repoFullName: String) async throws -> [String] {
        assertNotMainThread()
        let json = try await writer.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT branches_json FROM repo_capabilities WHERE repo_full_name = ?",
                arguments: [repoFullName.lowercased()]
            )
        }
        return json.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
            ?? []
    }

    package func loadWorkspaceRepositories(scope: WorkspaceScope) async throws -> [RepositorySummary] {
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

    package func replaceWorkspaceRepositories(scope: WorkspaceScope, repos: [RepositorySummary], fetchedAt: Date)
        async throws
    {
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

    package func cachedAccountLogin() async throws -> String? {
        assertNotMainThread()
        return try await writer.read { db in
            if let login = try String.fetchOne(db, sql: "SELECT account_login FROM cached_source_entities LIMIT 1") {
                return login
            }
            if let login = try String.fetchOne(db, sql: "SELECT account_login FROM nodes LIMIT 1") {
                return login
            }
            return try String.fetchOne(db, sql: "SELECT login FROM workspaces WHERE kind = 'personal' LIMIT 1")
        }
    }

    package func purgeAllCachedData() async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(
                sql: """
                        DELETE FROM cached_source_entities;
                        DELETE FROM node_memberships;
                        DELETE FROM nodes;
                        DELETE FROM node_ancestors;
                        DELETE FROM source_sync_state;
                        DELETE FROM workspaces;
                        DELETE FROM repo_capabilities;
                        DELETE FROM workspace_repos;
                        DELETE FROM http_validators;
                        DELETE FROM artifact_index;
                    """)
        }
    }
}
