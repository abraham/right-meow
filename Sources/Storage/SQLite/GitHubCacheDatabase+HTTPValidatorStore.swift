package import Domain
import Foundation
import GRDB

extension GitHubCacheDatabase {
    package func validator(for cacheKey: String) async throws -> HTTPValidatorRecord? {
        assertNotMainThread()
        return try await writer.read { db in
            guard
                let row = try Row.fetchOne(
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

    package func upsert(_ validator: HTTPValidatorRecord) async throws {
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

    package func invalidate(scope: WorkspaceScope, sourceKind: SourceKind) async throws {
        assertNotMainThread()
        try await writer.write { db in
            if sourceKind == .notifications {
                try db.execute(
                    sql: "DELETE FROM http_validators WHERE scope_key IN (?, 'global') AND source_kind = ?",
                    arguments: [scope.scopeKey, sourceKind.rawValue]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM http_validators WHERE scope_key = ? AND source_kind = ?",
                    arguments: [scope.scopeKey, sourceKind.rawValue]
                )
            }
        }
    }

    package func purgeAll() async throws {
        assertNotMainThread()
        try await writer.write { db in
            try db.execute(sql: "DELETE FROM http_validators")
        }
    }
}
