import Foundation
import Testing
import Domain
import Storage

@Suite("SQLite Storage & Artifacts Tests")
struct SQLiteStorageTests {
    @Test("UserStateDatabase persists snoozes, filters expired ones, and enforces redacted 500-row log cap")
    func userStateSnoozesAndRedactedLog() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let db = try await Task.detached { try UserStateDatabase(inMemory: true, maxActivityEntries: 5) }.value

        try await db.snooze(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#1"),
            scope: scope,
            title: "Active snooze",
            until: now.addingTimeInterval(3600),
            now: now
        )
        try await db.snooze(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#2"),
            scope: scope,
            title: "Expired snooze",
            until: now.addingTimeInterval(-60),
            now: now.addingTimeInterval(-3600)
        )

        let active = try await db.activeSnoozes(scope: scope, now: now)
        #expect(active.count == 1)
        #expect(active.first?.canonicalID == TaskCanonicalID("issue:abraham/right-meow#1"))

        try await db.unsnooze(canonicalID: TaskCanonicalID("issue:abraham/right-meow#1"))
        #expect(try await db.activeSnoozes(scope: scope, now: now).isEmpty)

        // Append 8 entries with synthetic secret-shaped strings -> cap at 5 and redact all tokens.
        let fakeGitHubToken = "gho" + "_1234567890abcdefghij"
        let fakeAuthHeader = "Authorization: " + "Bearer supersecretvalue123456 token=abc123def"
        for i in 0..<8 {
            await db.append(
                ActivityEntry(
                    timestamp: now.addingTimeInterval(TimeInterval(i)),
                    category: .api,
                    summary: "Call \(i) with \(fakeGitHubToken)",
                    endpointOrAction: "GET /user",
                    httpStatus: 200,
                    outcome: .ok,
                    redactedDetails: fakeAuthHeader
                )
            )
        }
        let entries = try await db.recentEntries(filter: .all, limit: 20)
        #expect(entries.count == 5)
        #expect(entries.first?.summary.contains("gho_") == false)
        #expect(entries.first?.summary.contains("[REDACTED]") == true)
        #expect(entries.first?.redactedDetails?.contains("supersecretvalue123456") == false)
        #expect(entries.first?.redactedDetails?.contains("[REDACTED]") == true)
    }

    @Test("GitHubCacheDatabase performs per-source atomic replacement, ghost-task GC, and preserves truncated slices")
    func perSourceSyncAndGhostCleanup() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value

        let item1 = makeTask(number: 1, sources: [.assignedIssue], now: now)
        let item2 = makeTask(number: 2, sources: [.assignedIssue], now: now)
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: "assigned_issue",
            items: [item1, item2],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )

        // Item 1 also gets a mention source slice.
        let item1Mention = makeTask(number: 1, sources: [.directMention], now: now)
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: "mention",
            items: [item1Mention],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )

        // Complete sync of assigned_issue drops #1 and #2, adds #3:
        // #2 has no other sources -> garbage-collected (zero ghosts).
        // #1 still has its mention slice -> survives with only .directMention!
        let item3 = makeTask(number: 3, sources: [.assignedIssue], now: now)
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: "assigned_issue",
            items: [item3],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )

        let snap = try await db.loadWorkspaceSnapshot(scope: scope)
        let ids = Set(snap.items.map(\.canonicalID.rawValue))
        #expect(ids == ["issue:abraham/right-meow#1", "issue:abraham/right-meow#3"])
        let surviving1 = snap.items.first { $0.canonicalID.rawValue == "issue:abraham/right-meow#1" }
        #expect(surviving1?.sources == [.directMention])

        // Truncated sync must NOT prune existing items.
        let item4 = makeTask(number: 4, sources: [.assignedIssue], now: now)
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: "assigned_issue",
            items: [item4],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: true)
        )
        let snapTrunc = try await db.loadWorkspaceSnapshot(scope: scope)
        #expect(Set(snapTrunc.items.map(\.canonicalID.rawValue)).contains("issue:abraham/right-meow#3"))
        #expect(Set(snapTrunc.items.map(\.canonicalID.rawValue)).contains("issue:abraham/right-meow#4"))
    }

    @Test("GitHubCacheDatabase persists HTTP validators, repo capabilities, and partial failure warnings")
    func validatorsCapabilitiesAndPartialErrors() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.organization(login: "acme-org")
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value

        let validator = HTTPValidatorRecord(
            cacheKey: "org:acme-org|notifications",
            scopeKey: scope.scopeKey,
            sourceKind: "notifications",
            requestFingerprint: "GET /notifications",
            etag: "\"abc123\"",
            lastModified: "Sun, 06 Dec 2026 12:00:00 GMT",
            pollIntervalSeconds: 60,
            fetchedAt: now,
            nextEligibleAt: now.addingTimeInterval(60)
        )
        try await db.upsert(validator)
        #expect(try await db.validator(for: validator.cacheKey) == validator)

        try await db.invalidate(scope: scope, sourceKind: "notifications")
        #expect(try await db.validator(for: validator.cacheKey) == nil)

        try await db.saveRepoCapability(
            RepoCapability(
                repoFullName: "acme-org/api",
                copilotAvailable: true,
                copilotBotGlobalID: "BOT_123",
                defaultBranch: "main",
                customAgents: ["performance-optimizer"]
            ),
            checkedAt: now,
            expiresAt: now.addingTimeInterval(86_400)
        )
        try await db.saveRepoBranches(
            repoFullName: "acme-org/api",
            branches: ["main", "develop"],
            expiresAt: now.addingTimeInterval(900)
        )
        let loadedCap = try await db.loadRepoCapability(repoFullName: "acme-org/api", now: now.addingTimeInterval(60))
        #expect(loadedCap?.copilotAvailable == true)
        #expect(loadedCap?.customAgents == ["performance-optimizer"])
        #expect(loadedCap?.branches == ["main", "develop"])

        try await db.recordSourceFailure(
            scope: scope,
            sourceKind: "notifications",
            status: .rateLimited,
            httpStatus: 403,
            message: "Rate limited",
            nextRetryAt: now.addingTimeInterval(600),
            at: now
        )
        let snap = try await db.loadWorkspaceSnapshot(scope: scope)
        #expect(snap.partialWarnings.count == 1)
        #expect(snap.partialWarnings.first?.source == "notifications")
    }

    @Test("DiskArtifactBlobStore writes atomically and evicts oldest blobs via LRU")
    func diskBlobStoreLRUEviction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rm-blob-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StoragePaths.temporary(root: root)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let cacheDB = try await Task.detached { try GitHubCacheDatabase(databaseURL: paths.githubCacheDatabaseURL) }.value
        let blobs = try await Task.detached {
            try DiskArtifactBlobStore(blobsDirectoryURL: paths.artifactBlobsDirectoryURL, cacheDatabase: cacheDB)
        }.value

        let key1 = try await blobs.writeBlob(Data(repeating: 0x41, count: 60), kind: .markdownBody, contentType: "text/markdown", ttl: 3600, now: now)
        let key2 = try await blobs.writeBlob(Data(repeating: 0x42, count: 60), kind: .markdownBody, contentType: "text/markdown", ttl: 3600, now: now.addingTimeInterval(10))
        let key3 = try await blobs.writeBlob(Data(repeating: 0x43, count: 60), kind: .markdownBody, contentType: "text/markdown", ttl: 3600, now: now.addingTimeInterval(20))

        // Touch key1 so key2 becomes the least-recently-used blob.
        _ = try await blobs.readBlob(key: key1, now: now.addingTimeInterval(30))

        try await blobs.enforceSizeLimit(maxBytes: 120)
        #expect(try await blobs.readBlob(key: key2, now: now.addingTimeInterval(31)) == nil)
        #expect(try await blobs.readBlob(key: key1, now: now.addingTimeInterval(31)) != nil)
        #expect(try await blobs.readBlob(key: key3, now: now.addingTimeInterval(31)) != nil)
    }

    @Test("Corrupted github-cache.sqlite self-heals on open without losing user-state.sqlite snoozes")
    func cacheCorruptionSelfHeals() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rm-heal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StoragePaths.temporary(root: root)
        try paths.ensureDirectoriesExist()

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let userDB = try await Task.detached { try UserStateDatabase(databaseURL: paths.userStateDatabaseURL) }.value
        try await userDB.snooze(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#7"),
            scope: scope,
            title: "Keep me safe",
            until: now.addingTimeInterval(7200),
            now: now
        )

        // Corrupt the cache file with garbage bytes.
        try Data("NOT A VALID SQLITE FILE!!!".utf8).write(to: paths.githubCacheDatabaseURL, options: .atomic)

        let healed = try await Task.detached {
            try GitHubCacheDatabase(
                databaseURL: paths.githubCacheDatabaseURL,
                blobsDirectoryURL: paths.artifactBlobsDirectoryURL
            )
        }.value
        #expect(healed.didSelfHealOnOpen == true)

        // Verify user-state.sqlite snooze is completely untouched.
        let snoozes = try await userDB.activeSnoozes(scope: scope, now: now)
        #expect(snoozes.count == 1)
        #expect(snoozes.first?.title == "Keep me safe")
    }

    private func makeTask(number: Int, sources: Set<TaskSource>, now: Date) -> TaskItem {
        TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#\(number)"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: number,
            title: "Issue #\(number)",
            url: URL(string: "https://github.com/abraham/right-meow/issues/\(number)")!,
            authorLogin: "abraham",
            sources: sources,
            updatedAt: now
        )
    }
}
