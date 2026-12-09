package import Foundation

package struct StoragePaths: Equatable, Sendable {
    package let userStateDatabaseURL: URL
    package let githubCacheDatabaseURL: URL
    package let artifactBlobsDirectoryURL: URL

    package init(
        userStateDatabaseURL: URL,
        githubCacheDatabaseURL: URL,
        artifactBlobsDirectoryURL: URL
    ) {
        self.userStateDatabaseURL = userStateDatabaseURL
        self.githubCacheDatabaseURL = githubCacheDatabaseURL
        self.artifactBlobsDirectoryURL = artifactBlobsDirectoryURL
    }

    package static func macOSDefault(fileManager: FileManager = .default) throws -> StoragePaths {
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("RightMeow", isDirectory: true)

        let caches = try fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("RightMeow", isDirectory: true)

        let blobs = caches.appendingPathComponent("blobs", isDirectory: true)
        return StoragePaths(
            userStateDatabaseURL: appSupport.appendingPathComponent("user-state.sqlite"),
            githubCacheDatabaseURL: caches.appendingPathComponent("github-cache.sqlite"),
            artifactBlobsDirectoryURL: blobs
        )
    }

    package static func temporary(root: URL) -> StoragePaths {
        let appSupport = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        let caches = root.appendingPathComponent("Caches", isDirectory: true)
        let blobs = caches.appendingPathComponent("blobs", isDirectory: true)
        return StoragePaths(
            userStateDatabaseURL: appSupport.appendingPathComponent("user-state.sqlite"),
            githubCacheDatabaseURL: caches.appendingPathComponent("github-cache.sqlite"),
            artifactBlobsDirectoryURL: blobs
        )
    }

    package func ensureDirectoriesExist(fileManager: FileManager = .default) throws {
        let dirs = [
            userStateDatabaseURL.deletingLastPathComponent(),
            githubCacheDatabaseURL.deletingLastPathComponent(),
            artifactBlobsDirectoryURL,
        ]
        for dir in dirs {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
    }

    package static func applyOwnerOnlyPermissions(to url: URL, fileManager: FileManager = .default) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
