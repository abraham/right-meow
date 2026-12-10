import GRDB

extension GitHubCacheDatabase {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_github_cache") { db in
            try db.execute(
                sql: """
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
        migrator.registerMigration("v2_issue_metadata") { db in
            try db.execute(sql: "ALTER TABLE cached_entities ADD COLUMN issue_metadata_json TEXT;")
        }
        migrator.registerMigration("v3_workflow_metadata") { db in
            try db.execute(sql: "ALTER TABLE cached_entities ADD COLUMN workflow_json TEXT;")
        }
        migrator.registerMigration("v4_author_avatar_url") { db in
            try db.execute(sql: "ALTER TABLE cached_entities ADD COLUMN author_avatar_url TEXT;")
        }
        migrator.registerMigration("v5_per_source_entities") { db in
            try db.execute(
                sql: """
                        CREATE TABLE cached_source_entities (
                            scope_key                      TEXT NOT NULL,
                            source_kind                    TEXT NOT NULL,
                            canonical_id                   TEXT NOT NULL,
                            account_login                  TEXT NOT NULL,
                            repo_owner                     TEXT NOT NULL,
                            repo_name                      TEXT NOT NULL,
                            kind                           TEXT NOT NULL,
                            number                         INTEGER,
                            title                          TEXT NOT NULL,
                            url                            TEXT NOT NULL,
                            author_login                   TEXT NOT NULL,
                            author_avatar_url              TEXT,
                            is_author_bot                  INTEGER NOT NULL DEFAULT 0,
                            sources_json                   TEXT NOT NULL,
                            is_open                        INTEGER NOT NULL DEFAULT 1,
                            updated_at                     REAL NOT NULL,
                            last_human_activity_at         REAL,
                            last_activity_by_current_user  INTEGER NOT NULL DEFAULT 0,
                            pr_health_json                 TEXT,
                            issue_metadata_json            TEXT,
                            workflow_json                  TEXT,
                            copilot_state                  TEXT,
                            linked_pr_number               INTEGER,
                            linked_issue_number            INTEGER,
                            notification_thread_id         TEXT,
                            fetched_at                     REAL NOT NULL,
                            PRIMARY KEY (scope_key, source_kind, canonical_id)
                        );
                        CREATE INDEX idx_source_entities_scope_owner
                            ON cached_source_entities(scope_key, repo_owner COLLATE NOCASE);
                        CREATE INDEX idx_source_entities_canonical
                            ON cached_source_entities(canonical_id);
                        CREATE INDEX idx_source_entities_repo_num
                            ON cached_source_entities(repo_owner COLLATE NOCASE, repo_name COLLATE NOCASE, number);

                        DROP TABLE IF EXISTS entity_sources;
                        DROP TABLE IF EXISTS cached_entities;
                        DELETE FROM source_sync_state;
                        DELETE FROM http_validators
                        WHERE source_kind NOT IN ('workspace_repos', 'repo_branches');
                    """)
        }
        migrator.registerMigration("v6_source_sync_action_url") { db in
            try db.execute(sql: "ALTER TABLE source_sync_state ADD COLUMN action_url TEXT;")
        }
        // Normalized node cache (docs/github-fetch-redesign.md §8): one row per issue/PR with columns grouped by
        // `FieldTier` and a fetched-at time per tier, plus per-slice membership and the epic parent chain.
        migrator.registerMigration("v7_normalized_nodes") { db in
            try db.execute(
                sql: """
                        CREATE TABLE nodes (
                            canonical_id                   TEXT PRIMARY KEY,
                            node_id                        TEXT UNIQUE,
                            account_login                  TEXT NOT NULL,
                            repo_owner                     TEXT NOT NULL,
                            repo_name                      TEXT NOT NULL,
                            kind                           TEXT NOT NULL,
                            number                         INTEGER,
                            is_open                        INTEGER NOT NULL DEFAULT 1,
                            is_draft                       INTEGER NOT NULL DEFAULT 0,
                            updated_at                     REAL NOT NULL,
                            identity_fetched_at            REAL NOT NULL,
                            title                          TEXT,
                            url                            TEXT,
                            author_login                   TEXT,
                            author_avatar_url              TEXT,
                            is_author_bot                  INTEGER NOT NULL DEFAULT 0,
                            last_human_activity_at         REAL,
                            last_activity_by_current_user  INTEGER NOT NULL DEFAULT 0,
                            labels_json                    TEXT,
                            review_decision                TEXT,
                            additions                      INTEGER,
                            deletions                      INTEGER,
                            issue_type                     TEXT,
                            content_updated_at             REAL,
                            content_fetched_at             REAL,
                            checks_state                   TEXT,
                            checks_failing_count           INTEGER,
                            mergeable_state                TEXT,
                            unresolved_threads             TEXT,
                            workflows_awaiting_approval    INTEGER NOT NULL DEFAULT 0,
                            open_blocker_count             INTEGER NOT NULL DEFAULT 0,
                            volatile_fetched_at            REAL,
                            project_statuses_json          TEXT,
                            slow_metadata_fetched_at       REAL
                        );
                        CREATE INDEX idx_nodes_owner ON nodes(repo_owner COLLATE NOCASE);

                        CREATE TABLE node_memberships (
                            scope_key     TEXT NOT NULL,
                            source_kind   TEXT NOT NULL,
                            canonical_id  TEXT NOT NULL REFERENCES nodes(canonical_id) ON DELETE CASCADE,
                            sources_json  TEXT NOT NULL,
                            fetched_at    REAL NOT NULL,
                            PRIMARY KEY (scope_key, source_kind, canonical_id)
                        );
                        CREATE INDEX idx_node_memberships_node ON node_memberships(canonical_id);

                        CREATE TABLE node_ancestors (
                            child_canonical_id   TEXT PRIMARY KEY,
                            parent_canonical_id  TEXT NOT NULL,
                            fetched_at           REAL NOT NULL
                        );
                    """)
        }
        // Fetch redesign Phase 3 cutover: work searches now write `nodes`, so their per-source copies go. Notification
        // and Copilot observations stay in `cached_source_entities`.
        migrator.registerMigration("v8_work_searches_to_nodes") { db in
            try db.execute(
                sql: """
                        DELETE FROM cached_source_entities
                        WHERE source_kind IN (
                            'authored_pr', 'assigned_pr', 'review_requested', 'assigned_issue', 'mention', 'owned_repo'
                        );
                    """)
        }
        return migrator
    }
}
