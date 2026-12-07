import Domain
package import Foundation
import GRDB

/// Rebuildable SQLite WAL cache (`github-cache.sqlite`) with self-healing corruption recovery.
package final class GitHubCacheDatabase: GitHubCacheStore, HTTPValidatorStore, Sendable {
    internal let writer: any DatabaseWriter
    package let didSelfHealOnOpen: Bool

    package init(databaseURL: URL, blobsDirectoryURL: URL? = nil) throws {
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
        } catch let error as DatabaseError where Self.isRebuildableOpenFailure(error) {
            // Rebuildable cache: delete corrupted SQLite + WAL/SHM + optional blobs and recreate cleanly.
            Self.removeDatabaseFiles(at: databaseURL, blobsDirectoryURL: blobsDirectoryURL)
            let pool = try Self.openAndMigratePool(at: databaseURL)
            StoragePaths.applyOwnerOnlyPermissions(to: databaseURL)
            self.writer = pool
            self.didSelfHealOnOpen = true
        }
    }

    /// Corruption and failed migrations are fixed by rebuilding. Environmental failures (busy/locked by another
    /// process, disk full, I/O, permissions) are not, so they are rethrown for the storage recovery screen instead
    /// of deleting a database that may be fine.
    private static func isRebuildableOpenFailure(_ error: DatabaseError) -> Bool {
        let environmental: [ResultCode] = [
            .SQLITE_BUSY, .SQLITE_LOCKED, .SQLITE_IOERR, .SQLITE_FULL, .SQLITE_CANTOPEN, .SQLITE_PERM,
            .SQLITE_READONLY, .SQLITE_NOMEM, .SQLITE_INTERRUPT, .SQLITE_AUTH, .SQLITE_NOLFS,
        ]
        return !environmental.contains(error.resultCode)
    }

    package init(inMemory: Bool = true) throws {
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
}
