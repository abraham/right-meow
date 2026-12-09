import Domain
import Foundation
import Storage
import Testing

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
            sourceKind: .assignedIssue,
            items: [item1, item2],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )

        // Item 1 also gets a mention source slice.
        let item1Mention = makeTask(number: 1, sources: [.directMention], now: now)
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .mention,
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
            sourceKind: .assignedIssue,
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
            sourceKind: .assignedIssue,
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
            sourceKind: .notifications,
            requestFingerprint: "GET /notifications",
            etag: "\"abc123\"",
            lastModified: "Sun, 06 Dec 2026 12:00:00 GMT",
            pollIntervalSeconds: 60,
            fetchedAt: now,
            nextEligibleAt: now.addingTimeInterval(60)
        )
        try await db.upsert(validator)
        #expect(try await db.validator(for: validator.cacheKey) == validator)

        try await db.invalidate(scope: scope, sourceKind: .notifications)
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
            sourceKind: .notifications,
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rm-blob-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StoragePaths.temporary(root: root)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let cacheDB = try await Task.detached { try GitHubCacheDatabase(databaseURL: paths.githubCacheDatabaseURL) }
            .value
        let blobs = try await Task.detached {
            try DiskArtifactBlobStore(blobsDirectoryURL: paths.artifactBlobsDirectoryURL, cacheDatabase: cacheDB)
        }.value

        let key1 = try await blobs.writeBlob(
            Data(repeating: 0x41, count: 60), kind: .markdownBody, contentType: "text/markdown", ttl: 3600, now: now)
        let key2 = try await blobs.writeBlob(
            Data(repeating: 0x42, count: 60), kind: .markdownBody, contentType: "text/markdown", ttl: 3600,
            now: now.addingTimeInterval(10))
        let key3 = try await blobs.writeBlob(
            Data(repeating: 0x43, count: 60), kind: .markdownBody, contentType: "text/markdown", ttl: 3600,
            now: now.addingTimeInterval(20))

        // Touch key1 so key2 becomes the least-recently-used blob.
        _ = try await blobs.readBlob(key: key1, now: now.addingTimeInterval(30))

        try await blobs.enforceSizeLimit(maxBytes: 120)
        #expect(try await blobs.readBlob(key: key2, now: now.addingTimeInterval(31)) == nil)
        #expect(try await blobs.readBlob(key: key1, now: now.addingTimeInterval(31)) != nil)
        #expect(try await blobs.readBlob(key: key3, now: now.addingTimeInterval(31)) != nil)
    }

    @Test("Corrupted github-cache.sqlite self-heals on open without losing user-state.sqlite snoozes")
    func cacheCorruptionSelfHeals() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rm-heal-\(UUID().uuidString)", isDirectory: true)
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

    @Test("An environmental open failure (permissions) is rethrown instead of wiping a healthy github-cache.sqlite")
    func cacheOpenFailureDoesNotWipe() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "rm-noheal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StoragePaths.temporary(root: root)
        try paths.ensureDirectoriesExist()
        let cacheURL = paths.githubCacheDatabaseURL
        let workspaces = [WorkspaceSummary(scope: .organization(login: "acme-org"))]

        try await Task.detached {
            let cache = try GitHubCacheDatabase(databaseURL: cacheURL)
            try await cache.saveWorkspaces(workspaces, syncedAt: Date(timeIntervalSince1970: 1_700_000_000))
        }.value

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: cacheURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheURL.path) }
        await #expect(throws: (any Error).self) {
            try await Task.detached { _ = try GitHubCacheDatabase(databaseURL: cacheURL) }.value
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheURL.path)
        let reopened = try await Task.detached { try GitHubCacheDatabase(databaseURL: cacheURL) }.value
        #expect(reopened.didSelfHealOnOpen == false)
        #expect(try await reopened.loadWorkspaces() == workspaces)
    }

    @Test("SecretRedactor scrubs GitHub tokens, Bearer headers, query tokens, JWTs, and PEM private keys")
    func secretRedactorComprehensiveScrubbing() {
        let classic = "ghp" + "_" + String(repeating: "a", count: 24)
        let oauth = "gho" + "_" + String(repeating: "b", count: 24)
        let fineGrained = "github" + "_pat_" + String(repeating: "c", count: 24)
        let jwt = "eyJabcdefghij.eyJklmnopqrst.uvwxyz0123456789"
        let bearerValue = "secret_bearer_token_987654321"
        let authHeader = "Authorization: " + "Bearer " + bearerValue
        let pemHeader = "-----BEGIN " + "RSA PRIVATE KEY-----"
        let pemFooter = "-----END " + "RSA PRIVATE KEY-----"
        let sample = """
            classic=\(classic)
            oauth=\(oauth)
            fg=\(fineGrained)
            \(authHeader)
            access_token=raw_access_token_xyz
            client_secret=raw_client_secret_xyz
            {"password":"raw_json_password", "access_token": "raw_json_access_token"}
            https://octocat:raw_url_password@example.com/path
            jwt=\(jwt)
            \(pemHeader)
            MIIEowIBAAKCAQEA
            \(pemFooter)
            """

        let redacted = SecretRedactor.redact(sample)
        #expect(!redacted.contains(classic))
        #expect(!redacted.contains(oauth))
        #expect(!redacted.contains(fineGrained))
        #expect(!redacted.contains(bearerValue))
        #expect(!redacted.contains("raw_access_token_xyz"))
        #expect(!redacted.contains("raw_client_secret_xyz"))
        #expect(!redacted.contains("raw_json_password"))
        #expect(!redacted.contains("raw_json_access_token"))
        #expect(!redacted.contains("raw_url_password"))
        #expect(redacted.contains("https://octocat:[REDACTED]@example.com/path"))
        #expect(!redacted.contains(jwt))
        #expect(!redacted.contains("MIIEowIBAAKCAQEA"))
        #expect(redacted.contains("[REDACTED]"))
    }

    @Test("GitHubCacheDatabase applies write-through optimistic patches and purgeAllCachedData wipes all tables")
    func optimisticPatchesAndFullPurge() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let task = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#42"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 42,
            title: "Original Issue",
            url: URL(string: "https://github.com/abraham/right-meow/issues/42")!,
            authorLogin: "sara",
            sources: [.assignedIssue],
            isOpen: true,
            updatedAt: now,
            notificationThreadID: "thread-42"
        )
        let notifTask = TaskItem(
            canonicalID: task.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 42,
            title: "Original Issue",
            url: task.url,
            authorLogin: "sara",
            sources: [.unreadNotification(reason: .assign)],
            isOpen: true,
            updatedAt: now,
            notificationThreadID: "thread-42"
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .assignedIssue,
            items: [task],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .notifications,
            items: [notifTask],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )

        // 1. Mark notification done clears notificationThreadID & notifications slice while keeping assigned_issue
        try await db.applyOptimisticPatch(.markNotificationDone(canonicalID: task.canonicalID, scope: scope))
        var loaded = try await db.loadWorkspaceSnapshot(scope: scope).items
        #expect(loaded.first?.notificationThreadID == nil)
        #expect(loaded.first?.sources == [.assignedIssue])

        // 2. Copilot assignment records .queued state and links copilot_tasks source
        try await db.applyOptimisticPatch(
            .recordCopilotAssigned(
                canonicalID: task.canonicalID,
                scope: scope,
                taskID: "issue-42",
                updatedAt: now.addingTimeInterval(60)
            )
        )
        loaded = try await db.loadWorkspaceSnapshot(scope: scope).items
        #expect(loaded.first?.copilotState == .queued)
        #expect(loaded.first?.sources.contains(.copilotAgentTask(taskID: "issue-42")) == true)

        // 3. Close and reopen toggle isOpen cleanly
        try await db.applyOptimisticPatch(
            .setOpenState(canonicalID: task.canonicalID, isOpen: false, updatedAt: now.addingTimeInterval(120)))
        #expect(try await db.loadWorkspaceSnapshot(scope: scope).items.first?.isOpen == false)
        try await db.applyOptimisticPatch(
            .setOpenState(canonicalID: task.canonicalID, isOpen: true, updatedAt: now.addingTimeInterval(180)))
        #expect(try await db.loadWorkspaceSnapshot(scope: scope).items.first?.isOpen == true)

        // 4. purgeAllCachedData wipes cached tasks and validators completely
        let validator = HTTPValidatorRecord(
            cacheKey: "personal:abraham|notifications",
            scopeKey: scope.scopeKey,
            sourceKind: .notifications,
            requestFingerprint: "GET /notifications",
            etag: "\"e1\"",
            fetchedAt: now,
            nextEligibleAt: now.addingTimeInterval(60)
        )
        try await db.upsert(validator)
        try await db.purgeAllCachedData()
        #expect(try await db.loadWorkspaceSnapshot(scope: scope).items.isEmpty)
        #expect(try await db.validator(for: validator.cacheKey) == nil)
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

    @Test("GitHubCacheDatabase persists IssueMetadata and WorkflowMetadata across notification-only updates")
    func issueMetadataPersistenceAndPreservation() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let metadata = IssueMetadata(
            labels: ["epic"],
            issueType: "Epic",
            ancestorIssueIDs: [TaskCanonicalID("issue:abraham/right-meow#1")],
            openBlockerCount: 2
        )
        let workflow = WorkflowMetadata(labels: ["epic", "status: backlog"], projectStatuses: ["Backlog"])
        let issue = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#77"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 77,
            title: "Sub-epic",
            url: URL(string: "https://github.com/abraham/right-meow/issues/77")!,
            authorLogin: "abraham",
            sources: [.assignedIssue],
            updatedAt: now,
            issueMetadata: metadata,
            workflow: workflow
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .assignedIssue,
            items: [issue],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )

        // Notification sync without issueMetadata must preserve stored IssueMetadata.
        let notifUpdate = TaskItem(
            canonicalID: issue.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 77,
            title: "Sub-epic",
            url: issue.url,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .comment)],
            updatedAt: now.addingTimeInterval(30),
            issueMetadata: nil,
            notificationThreadID: "thread-77"
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .notifications,
            items: [notifUpdate],
            syncMeta: SourceSyncMetadata(
                attemptedAt: now.addingTimeInterval(30), succeededAt: now.addingTimeInterval(30))
        )

        let loadedAfterNotif = try await db.loadWorkspaceSnapshot(scope: scope).items.first
        #expect(loadedAfterNotif?.issueMetadata == metadata)
        #expect(loadedAfterNotif?.workflow == workflow)

        // Fresh GraphQL sync removing the epic label overwrites stored IssueMetadata.
        let updatedMetadata = IssueMetadata(labels: [], issueType: "Task", ancestorIssueIDs: [])
        let updatedIssue = TaskItem(
            canonicalID: issue.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 77,
            title: "Sub-epic",
            url: issue.url,
            authorLogin: "abraham",
            sources: [.assignedIssue],
            updatedAt: now.addingTimeInterval(60),
            issueMetadata: updatedMetadata,
            workflow: WorkflowMetadata(labels: [], projectStatuses: ["In progress"])
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .assignedIssue,
            items: [updatedIssue],
            syncMeta: SourceSyncMetadata(
                attemptedAt: now.addingTimeInterval(60), succeededAt: now.addingTimeInterval(60))
        )

        let loadedAfterUpdate = try await db.loadWorkspaceSnapshot(scope: scope).items.first
        #expect(loadedAfterUpdate?.issueMetadata == updatedMetadata)
        #expect(loadedAfterUpdate?.workflow == WorkflowMetadata(labels: [], projectStatuses: ["In progress"]))
    }

    @Test("GitHubCacheDatabase persists workflowsAwaitingApprovalCount and clears it via markWorkflowsApproved")
    func workflowsAwaitingApprovalPersistenceAndPatch() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let pr = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#88"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 88,
            title: "Contributor PR",
            url: URL(string: "https://github.com/abraham/right-meow/pull/88")!,
            authorLogin: "new-contributor",
            sources: [.ownedRepository],
            updatedAt: now,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: .unknown(reason: "no_checks"),
                reviewDecision: .unknown(reason: "none"),
                hasUnresolvedReviewThreads: .known(false),
                workflowsAwaitingApprovalCount: 3
            )
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .ownedRepo,
            items: [pr],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now, isTruncated: false)
        )

        let stored = try #require(try await db.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(stored.prHealth?.workflowsAwaitingApprovalCount == 3)

        try await db.applyOptimisticPatch(
            .markWorkflowsApproved(canonicalID: pr.canonicalID, updatedAt: now.addingTimeInterval(30))
        )
        let patched = try #require(try await db.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(patched.prHealth?.workflowsAwaitingApprovalCount == 0)
        #expect(patched.prHealth?.checksState == .known(.pending))
    }

    @Test("GitHubCacheDatabase persists authorAvatarURL and replaces synthetic github author on GraphQL sync")
    func authorAvatarURLPersistence() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let avatarURL = URL(string: "https://avatars.githubusercontent.com/u/99?s=64")!

        let notifPR = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#91"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 91,
            title: "From notification",
            url: URL(string: "https://github.com/abraham/right-meow/pull/91")!,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .reviewRequested)],
            updatedAt: now,
            notificationThreadID: "t-91"
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .notifications,
            items: [notifPR],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )

        let graphQLPR = TaskItem(
            canonicalID: notifPR.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 91,
            title: "From notification",
            url: notifPR.url,
            authorLogin: "alice",
            authorAvatarURL: avatarURL,
            sources: [.reviewRequestedDirectly],
            updatedAt: now.addingTimeInterval(10)
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .reviewRequested,
            items: [graphQLPR],
            syncMeta: SourceSyncMetadata(
                attemptedAt: now.addingTimeInterval(10), succeededAt: now.addingTimeInterval(10))
        )

        let stored = try #require(try await db.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(stored.authorLogin == "alice")
        #expect(stored.authorAvatarURL == avatarURL)
    }

    @Test("GitHubCacheDatabase merges multi-source slices via TaskDeduplicator regardless of sync arrival order")
    func multiSourceSyncOrderIndependence() async throws {
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let authoredPR = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Bump GRDB to 7.13",
            url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
            authorLogin: "dependabot[bot]",
            isAuthorBot: true,
            sources: [.authoredPR],
            isOpen: false,
            updatedAt: now,
            lastHumanActivityAt: now,
            lastActivityByCurrentUser: true,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.conflicting),
                checksState: .unknown(reason: "computing"),
                reviewDecision: .known(.changesRequested),
                hasUnresolvedReviewThreads: .unknown(reason: "unfetched"),
                additions: 12,
                deletions: 4
            ),
            workflow: WorkflowMetadata(labels: ["dependencies"], projectStatuses: ["In review"])
        )
        let mentionPR = TaskItem(
            canonicalID: authoredPR.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Bump GRDB to 7.13",
            url: authoredPR.url,
            authorLogin: "dependabot[bot]",
            isAuthorBot: true,
            sources: [.directMention],
            isOpen: false,
            updatedAt: now.addingTimeInterval(10),
            lastHumanActivityAt: now.addingTimeInterval(10),
            lastActivityByCurrentUser: true,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .unknown(reason: "computing"),
                checksState: .known(.failing(count: 2)),
                reviewDecision: .unknown(reason: "none"),
                hasUnresolvedReviewThreads: .known(true),
                additions: nil,
                deletions: nil
            )
        )
        // Notification arrives with synthetic author "github", isAuthorBot=false, isOpen=true,
        // lastActivityByCurrentUser=false, and an issue: canonical ID for the same PR number.
        let notification = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 418,
            title: "Bump GRDB to 7.13",
            url: URL(string: "https://github.com/abraham/right-meow/issues/418")!,
            authorLogin: "github",
            isAuthorBot: false,
            sources: [.unreadNotification(reason: .comment)],
            isOpen: true,
            updatedAt: now.addingTimeInterval(30),
            lastHumanActivityAt: now.addingTimeInterval(30),
            lastActivityByCurrentUser: false,
            notificationThreadID: "thread-418"
        )
        // Copilot session arrives with placeholder title, /copilot/tasks/ URL, and linkedPRNumber=418.
        let copilotTask = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#418"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 418,
            title: "Copilot cloud agent task",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/t-418")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "t-418")],
            isOpen: true,
            updatedAt: now.addingTimeInterval(60),
            lastHumanActivityAt: now.addingTimeInterval(60),
            lastActivityByCurrentUser: false,
            copilotState: .waitingForUser,
            linkedPRNumber: 418
        )

        let slices: [(SourceKind, [TaskItem])] = [
            (.authoredPR, [authoredPR]),
            (.mention, [mentionPR]),
            (.notifications, [notification]),
            (.copilotTasks, [copilotTask]),
        ]

        let forwardDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        for (kind, items) in slices {
            try await forwardDB.applySourceSync(
                accountLogin: "abraham",
                scope: scope,
                sourceKind: kind,
                items: items,
                syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
            )
        }

        let reversedDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        for (kind, items) in slices.reversed() {
            try await reversedDB.applySourceSync(
                accountLogin: "abraham",
                scope: scope,
                sourceKind: kind,
                items: items,
                syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
            )
        }

        let forwardItems = try await forwardDB.loadWorkspaceSnapshot(scope: scope).items
        let reversedItems = try await reversedDB.loadWorkspaceSnapshot(scope: scope).items
        #expect(forwardItems == reversedItems)
        #expect(forwardItems.count == 1)

        let merged = try #require(forwardItems.first)
        #expect(merged.canonicalID == TaskCanonicalID("pr:abraham/right-meow#418"))
        #expect(merged.kind == .pullRequest)
        #expect(merged.title == "Bump GRDB to 7.13")
        #expect(merged.url == authoredPR.url)
        #expect(merged.authorLogin == "dependabot[bot]")
        #expect(merged.isAuthorBot == true)
        #expect(merged.isOpen == false)
        #expect(merged.lastActivityByCurrentUser == true)
        #expect(merged.notificationThreadID == "thread-418")
        #expect(merged.copilotState == .waitingForUser)
        #expect(merged.prHealth?.mergeableState == .known(.conflicting))
        #expect(merged.prHealth?.checksState == .known(.failing(count: 2)))
        #expect(merged.prHealth?.reviewDecision == .known(.changesRequested))
        #expect(merged.prHealth?.hasUnresolvedReviewThreads == .known(true))
        #expect(merged.workflow == authoredPR.workflow)
        #expect(
            merged.sources == [
                .authoredPR,
                .directMention,
                .unreadNotification(reason: .comment),
                .copilotAgentTask(taskID: "t-418"),
            ])

        // Cross-kind optimistic markNotificationDone using pr: ID clears the issue:-keyed notification slice.
        try await forwardDB.applyOptimisticPatch(
            .markNotificationDone(canonicalID: merged.canonicalID, scope: scope))
        let afterDone = try #require(try await forwardDB.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(afterDone.notificationThreadID == nil)
        #expect(!afterDone.sources.contains(.unreadNotification(reason: .comment)))
        #expect(afterDone.sources.contains(.authoredPR))
    }

    @Test(
        "GitHubCacheDatabase clears stale per-source fields when a slice updates or empties and collapses intra-slice duplicates"
    )
    func perSourceFieldCleanupAndIntraSliceDedup() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let pr = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#500"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 500,
            title: "Ship per-source cache",
            url: URL(string: "https://github.com/abraham/right-meow/pull/500")!,
            authorLogin: "abraham",
            sources: [.authoredPR],
            updatedAt: now
        )
        let copilotInProgress = TaskItem(
            canonicalID: pr.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 500,
            title: "Copilot cloud agent task",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/t1")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "t1")],
            updatedAt: now.addingTimeInterval(20),
            copilotState: .inProgress,
            linkedPRNumber: 500
        )
        let copilotWaiting = TaskItem(
            canonicalID: pr.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 500,
            title: "Copilot cloud agent task",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/t2")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "t2")],
            updatedAt: now.addingTimeInterval(10),
            copilotState: .waitingForUser,
            linkedPRNumber: 500
        )
        let notif = TaskItem(
            canonicalID: pr.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 500,
            title: pr.title,
            url: pr.url,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .comment)],
            updatedAt: now.addingTimeInterval(30),
            notificationThreadID: "thread-500"
        )

        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .authoredPR, items: [pr],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now))
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .copilotTasks,
            items: [copilotInProgress, copilotWaiting],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now))
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .notifications, items: [notif],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now))

        // Both intra-slice Copilot sessions are preserved and higher-priority waitingForUser wins.
        let initial = try #require(try await db.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(initial.copilotState == .waitingForUser)
        #expect(initial.sources.contains(.copilotAgentTask(taskID: "t1")))
        #expect(initial.sources.contains(.copilotAgentTask(taskID: "t2")))
        #expect(initial.notificationThreadID == "thread-500")

        // Updating copilotTasks to completed replaces waitingForUser cleanly (no sticky state).
        let copilotCompleted = TaskItem(
            canonicalID: pr.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 500,
            title: "Copilot cloud agent task",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/t2")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "t2")],
            updatedAt: now.addingTimeInterval(40),
            copilotState: .completed,
            linkedPRNumber: 500
        )
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .copilotTasks, items: [copilotCompleted],
            syncMeta: SourceSyncMetadata(
                attemptedAt: now.addingTimeInterval(40), succeededAt: now.addingTimeInterval(40))
        )
        let afterCompleted = try #require(try await db.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(afterCompleted.copilotState == .completed)

        // Emptying copilotTasks and notifications clears copilotState & notificationThreadID while keeping authoredPR.
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .copilotTasks, items: [],
            syncMeta: SourceSyncMetadata(
                attemptedAt: now.addingTimeInterval(50), succeededAt: now.addingTimeInterval(50))
        )
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .notifications, items: [],
            syncMeta: SourceSyncMetadata(
                attemptedAt: now.addingTimeInterval(50), succeededAt: now.addingTimeInterval(50))
        )
        let afterCleared = try #require(try await db.loadWorkspaceSnapshot(scope: scope).items.first)
        #expect(afterCleared.copilotState == nil)
        #expect(afterCleared.notificationThreadID == nil)
        #expect(afterCleared.sources == [.authoredPR])
    }

    @Test("markReviewed removes review-only PR without leaving an empty-sources ghost")
    func markReviewedRemovesReviewOnlyPR() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.organization(login: "acme-org")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let reviewPR = TaskItem(
            canonicalID: TaskCanonicalID("pr:acme-org/api#77"),
            repoOwner: "acme-org",
            repoName: "api",
            kind: .pullRequest,
            number: 77,
            title: "Review only",
            url: URL(string: "https://github.com/acme-org/api/pull/77")!,
            authorLogin: "sara",
            sources: [.reviewRequestedDirectly],
            updatedAt: now,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: .known(.passing),
                reviewDecision: .known(.reviewRequired),
                hasUnresolvedReviewThreads: .known(false)
            )
        )
        try await db.applySourceSync(
            accountLogin: "abraham",
            scope: scope,
            sourceKind: .reviewRequested,
            items: [reviewPR],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )

        try await db.applyOptimisticPatch(
            .markReviewed(
                canonicalID: reviewPR.canonicalID,
                scope: scope,
                decision: .approved,
                updatedAt: now.addingTimeInterval(10)
            )
        )
        #expect(try await db.loadWorkspaceSnapshot(scope: scope).items.isEmpty)
    }

    @Test("UserStateDatabase queries recently expired snoozes within window and reads back ranking diagnostics")
    func recentlyExpiredSnoozesAndRankingDiagnostics() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let otherScope = WorkspaceScope.organization(login: "acme-org")
        let db = try await Task.detached { try UserStateDatabase(inMemory: true) }.value

        let activeID = TaskCanonicalID("issue:abraham/right-meow#1")
        let recentID = TaskCanonicalID("issue:abraham/right-meow#2")
        let staleID = TaskCanonicalID("issue:abraham/right-meow#3")
        let otherScopeID = TaskCanonicalID("issue:acme-org/api#4")

        try await db.snooze(
            canonicalID: activeID, scope: scope, title: "Still snoozed",
            until: now.addingTimeInterval(600), now: now.addingTimeInterval(-3_600))
        try await db.snooze(
            canonicalID: recentID, scope: scope, title: "Recently woke",
            until: now.addingTimeInterval(-300), now: now.addingTimeInterval(-3_600))
        try await db.snooze(
            canonicalID: staleID, scope: scope, title: "Expired long ago",
            until: now.addingTimeInterval(-10_800), now: now.addingTimeInterval(-14_400))
        try await db.snooze(
            canonicalID: otherScopeID, scope: otherScope, title: "Other scope woke",
            until: now.addingTimeInterval(-300), now: now.addingTimeInterval(-3_600))

        let expired = try await db.recentlyExpiredSnoozes(scope: scope, within: 7_200, now: now)
        #expect(expired.map(\.canonicalID) == [recentID])

        try await db.recordRankingDiagnostic(signalID: "issue.assigned", event: .shownAsTop, now: now)
        try await db.recordRankingDiagnostic(signalID: "issue.assigned", event: .shownAsTop, now: now)
        try await db.recordRankingDiagnostic(signalID: "issue.assigned", event: .skipped, now: now)
        try await db.recordRankingDiagnostic(signalID: "pr.authored.ci_failing", event: .acted, now: now)
        try await db.recordRankingDiagnostic(signalID: "pr.authored.ci_failing", event: .snoozed, now: now)

        let diagnostics = try await db.rankingDiagnostics()
        #expect(diagnostics.count == 2)
        #expect(diagnostics[0].signalID == "issue.assigned")
        #expect(diagnostics[0].shownAsTop == 2)
        #expect(diagnostics[0].skippedCount == 1)
        #expect(diagnostics[0].actedCount == 0)
        #expect(diagnostics[1].signalID == "pr.authored.ci_failing")
        #expect(diagnostics[1].actedCount == 1)
        #expect(diagnostics[1].snoozedCount == 1)
    }

    @Test(
        "updateCachedPullRequest refreshes PR health, open state, and workflow across slices while preserving provenance and ignoring missing PRs"
    )
    func updateCachedPullRequestPreservesProvenanceAndIgnoresMissing() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.personal(ownerLogin: "abraham")
        let otherScope = WorkspaceScope.organization(login: "acme-org")
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let authoredPR = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#601"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 601,
            title: "Original PR title",
            url: URL(string: "https://github.com/abraham/right-meow/pull/601")!,
            authorLogin: "abraham",
            sources: [.authoredPR],
            isOpen: true,
            updatedAt: now,
            lastHumanActivityAt: now,
            lastActivityByCurrentUser: true,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: .known(.pending),
                reviewDecision: .known(.reviewRequired),
                hasUnresolvedReviewThreads: .known(false)
            ),
            workflow: WorkflowMetadata(labels: ["wip"], projectStatuses: ["In progress"])
        )
        let notifPR = TaskItem(
            canonicalID: authoredPR.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 601,
            title: "Original PR title",
            url: authoredPR.url,
            authorLogin: "github",
            sources: [.unreadNotification(reason: .reviewRequested)],
            isOpen: true,
            updatedAt: now,
            notificationThreadID: "thread-601"
        )
        let linkedCopilot = TaskItem(
            canonicalID: authoredPR.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 601,
            title: "Copilot cloud agent task",
            url: URL(string: "https://github.com/abraham/right-meow/copilot/tasks/t-601")!,
            authorLogin: "copilot-swe-agent[bot]",
            isAuthorBot: true,
            sources: [.copilotAgentTask(taskID: "t-601")],
            isOpen: true,
            updatedAt: now,
            copilotState: .inProgress,
            linkedPRNumber: 601
        )
        let unrelatedIssue = makeTask(number: 999, sources: [.assignedIssue], now: now)

        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .authoredPR, items: [authoredPR],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now))
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .notifications, items: [notifPR],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now))
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .copilotTasks, items: [linkedCopilot],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now))
        try await db.applySourceSync(
            accountLogin: "abraham", scope: scope, sourceKind: .assignedIssue, items: [unrelatedIssue],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now))
        try await db.recordSourceFailure(
            scope: scope,
            sourceKind: .graphQLPartial,
            status: .error,
            httpStatus: 502,
            message: "Partial timeout",
            nextRetryAt: nil,
            at: now
        )

        let later = now.addingTimeInterval(120)
        let refreshedPR = TaskItem(
            canonicalID: authoredPR.canonicalID,
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 601,
            title: "Updated PR title",
            url: authoredPR.url,
            authorLogin: "abraham",
            sources: [],
            isOpen: false,
            updatedAt: later,
            lastHumanActivityAt: later,
            lastActivityByCurrentUser: false,
            prHealth: PRHealth(
                isDraft: false,
                mergeableState: .known(.clean),
                checksState: .known(.passing),
                reviewDecision: .known(.approved),
                hasUnresolvedReviewThreads: .known(false)
            ),
            workflow: WorkflowMetadata(labels: ["ready"], projectStatuses: ["Done"])
        )

        try await db.updateCachedPullRequest(refreshedPR, scope: scope, fetchedAt: later)

        let snapshot = try await db.loadWorkspaceSnapshot(scope: scope)
        #expect(snapshot.items.count == 2)
        // source_sync_state partial warnings are untouched.
        #expect(snapshot.partialWarnings.count == 1)

        let updated = try #require(snapshot.items.first { $0.canonicalID == authoredPR.canonicalID })
        #expect(updated.title == "Updated PR title")
        #expect(updated.isOpen == false)
        #expect(updated.updatedAt == later)
        #expect(updated.lastActivityByCurrentUser == false)
        #expect(updated.prHealth?.checksState == .known(.passing))
        #expect(updated.prHealth?.reviewDecision == .known(.approved))
        #expect(updated.workflow == WorkflowMetadata(labels: ["ready"], projectStatuses: ["Done"]))
        // Slice provenance and per-source fields stay intact.
        #expect(
            updated.sources == [
                .authoredPR,
                .unreadNotification(reason: .reviewRequested),
                .copilotAgentTask(taskID: "t-601"),
            ]
        )
        #expect(updated.notificationThreadID == "thread-601")
        #expect(updated.copilotState == .inProgress)

        let untouched = try #require(snapshot.items.first { $0.canonicalID == unrelatedIssue.canonicalID })
        #expect(untouched.title == unrelatedIssue.title)

        // Updating a PR that does not exist in cache (or in another scope) does not create a ghost row.
        let ghostPR = TaskItem(
            canonicalID: TaskCanonicalID("pr:abraham/right-meow#777"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .pullRequest,
            number: 777,
            title: "Never synced",
            url: URL(string: "https://github.com/abraham/right-meow/pull/777")!,
            authorLogin: "abraham",
            sources: [],
            updatedAt: later
        )
        try await db.updateCachedPullRequest(ghostPR, scope: scope, fetchedAt: later)
        try await db.updateCachedPullRequest(refreshedPR, scope: otherScope, fetchedAt: later)
        #expect(try await db.loadWorkspaceSnapshot(scope: scope).items.count == 2)
        #expect(try await db.loadWorkspaceSnapshot(scope: otherScope).items.isEmpty)
    }

    @Test("source_sync_state next_retry_at reads back per source and transient clearing preserves rate-limit cooldowns")
    func sourceNextRetryDatesAndClearing() async throws {
        let db = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let scope = WorkspaceScope.organization(login: "acme-org")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let rateLimitReset = now.addingTimeInterval(600)
        let transientRetry = now.addingTimeInterval(60)

        try await db.recordSourceFailure(
            scope: scope,
            sourceKind: .notifications,
            status: .rateLimited,
            httpStatus: 429,
            message: "Notifications rate-limited",
            nextRetryAt: rateLimitReset,
            at: now
        )
        try await db.recordSourceFailure(
            scope: scope,
            sourceKind: .graphQLWork,
            status: .error,
            httpStatus: 503,
            message: "GitHub work server error (HTTP 503)",
            nextRetryAt: transientRetry,
            at: now
        )

        var retryDates = try await db.sourceNextRetryDates(scope: scope)
        #expect(retryDates[.notifications] == rateLimitReset)
        #expect(retryDates[.graphQLWork] == transientRetry)

        // Clearing transient retries (e.g. on network recovery) clears `.error` but preserves `.rateLimited`.
        try await db.clearTransientSourceRetries(scope: scope)
        retryDates = try await db.sourceNextRetryDates(scope: scope)
        #expect(retryDates[.graphQLWork] == nil)
        #expect(retryDates[.notifications] == rateLimitReset)

        // Clearing a recovered source resets both status (partial warning) and next_retry_at.
        try await db.clearSourceFailure(scope: scope, sourceKind: .notifications, at: now.addingTimeInterval(601))
        retryDates = try await db.sourceNextRetryDates(scope: scope)
        #expect(retryDates.isEmpty)
        let snap = try await db.loadWorkspaceSnapshot(scope: scope)
        #expect(snap.partialWarnings.contains { $0.source == SourceKind.notifications.rawValue } == false)
    }
}
