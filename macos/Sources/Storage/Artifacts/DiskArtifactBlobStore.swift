import CryptoKit
import Domain
package import Foundation
import GRDB

/// Content-addressed SHA-256 disk blob store indexed in `github-cache.sqlite` with LRU eviction.
package actor DiskArtifactBlobStore: ArtifactBlobStore {
    private let blobsDirectoryURL: URL
    private let cacheDatabase: GitHubCacheDatabase

    package init(blobsDirectoryURL: URL, cacheDatabase: GitHubCacheDatabase) throws {
        assertNotMainThread()
        self.blobsDirectoryURL = blobsDirectoryURL
        self.cacheDatabase = cacheDatabase
        try FileManager.default.createDirectory(at: blobsDirectoryURL, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blobsDirectoryURL.path)
    }

    package func readBlob(key: String, now: Date) async throws -> Data? {
        assertNotMainThread()
        let fileURL = blobsDirectoryURL.appendingPathComponent(key)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            try? await cacheDatabase.writer.write { db in
                try db.execute(sql: "DELETE FROM artifact_index WHERE blob_key = ?", arguments: [key])
            }
            return nil
        }

        let isValid: Bool = try await cacheDatabase.writer.read { db in
            guard
                let expiresAt: Double = try Double.fetchOne(
                    db,
                    sql: "SELECT expires_at FROM artifact_index WHERE blob_key = ?",
                    arguments: [key]
                )
            else {
                return false
            }
            return expiresAt > now.timeIntervalSince1970
        }

        if !isValid {
            try? FileManager.default.removeItem(at: fileURL)
            try? await cacheDatabase.writer.write { db in
                try db.execute(sql: "DELETE FROM artifact_index WHERE blob_key = ?", arguments: [key])
            }
            return nil
        }

        let data = try Data(contentsOf: fileURL)
        try? await cacheDatabase.writer.write { db in
            try db.execute(
                sql: "UPDATE artifact_index SET last_accessed_at = ? WHERE blob_key = ?",
                arguments: [now.timeIntervalSince1970, key]
            )
        }
        return data
    }

    package func writeBlob(
        _ data: Data,
        kind: ArtifactKind,
        contentType: String,
        ttl: TimeInterval,
        now: Date
    ) async throws -> String {
        assertNotMainThread()
        let digest = SHA256.hash(data: data)
        let key = digest.map { String(format: "%02x", $0) }.joined()
        let fileURL = blobsDirectoryURL.appendingPathComponent(key)

        try data.write(to: fileURL, options: .atomic)
        StoragePaths.applyOwnerOnlyPermissions(to: fileURL)

        let nowEpoch = now.timeIntervalSince1970
        let expiresEpoch = now.addingTimeInterval(ttl).timeIntervalSince1970
        try await cacheDatabase.writer.write { db in
            try db.execute(
                sql: """
                        INSERT OR REPLACE INTO artifact_index (
                            blob_key, artifact_kind, content_type, byte_size, created_at, last_accessed_at, expires_at
                        )
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [key, kind.rawValue, contentType, data.count, nowEpoch, nowEpoch, expiresEpoch]
            )
        }
        return key
    }

    package func enforceSizeLimit(maxBytes: Int) async throws {
        assertNotMainThread()
        let entriesToEvict: [String] = try await cacheDatabase.writer.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT blob_key, byte_size FROM artifact_index ORDER BY last_accessed_at ASC"
            )
            var total = rows.reduce(0) { $0 + ($1["byte_size"] as Int? ?? 0) }
            var evicted: [String] = []
            for row in rows where total > maxBytes {
                if let key: String = row["blob_key"] {
                    let size: Int = row["byte_size"] ?? 0
                    evicted.append(key)
                    total -= size
                }
            }
            for key in evicted {
                try db.execute(sql: "DELETE FROM artifact_index WHERE blob_key = ?", arguments: [key])
            }
            return evicted
        }

        let fm = FileManager.default
        for key in entriesToEvict {
            try? fm.removeItem(at: blobsDirectoryURL.appendingPathComponent(key))
        }
    }

    package func purgeAll() async throws {
        assertNotMainThread()
        try await cacheDatabase.writer.write { db in
            try db.execute(sql: "DELETE FROM artifact_index")
        }
        let fm = FileManager.default
        if let contents = try? fm.contentsOfDirectory(at: blobsDirectoryURL, includingPropertiesForKeys: nil) {
            for file in contents {
                try? fm.removeItem(at: file)
            }
        }
    }
}
