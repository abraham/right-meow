import Foundation
import Testing
import Domain
import GitHubAPI
import Storage
import TestSupport
import AppCore

private actor MockAuthClient: GitHubAuthProviding {
    var challenge: DeviceCodeChallenge
    var pollQueue: [DeviceTokenPollResult]
    var userToReturn: AuthenticatedUserResult
    var orgsToReturn: [WorkspaceSummary]

    init(
        challenge: DeviceCodeChallenge,
        pollQueue: [DeviceTokenPollResult],
        userToReturn: AuthenticatedUserResult,
        orgsToReturn: [WorkspaceSummary] = []
    ) {
        self.challenge = challenge
        self.pollQueue = pollQueue
        self.userToReturn = userToReturn
        self.orgsToReturn = orgsToReturn
    }

    func setNextSignIn(user: AuthenticatedUserResult, pollQueue: [DeviceTokenPollResult]) {
        self.userToReturn = user
        self.pollQueue = pollQueue
    }

    func requestDeviceCode(scopes: [String]) async throws -> DeviceCodeChallenge {
        challenge
    }

    func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult {
        guard !pollQueue.isEmpty else { return .expiredToken }
        return pollQueue.removeFirst()
    }

    func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult {
        userToReturn
    }

    func fetchOrganizations(token: String) async throws -> [WorkspaceSummary] {
        orgsToReturn
    }
}

private actor RecordingSleep {
    private(set) var recordedIntervals: [TimeInterval] = []
    func sleep(_ seconds: TimeInterval) async throws {
        recordedIntervals.append(seconds)
    }
}

private actor RecordingSystemIO: URLOpening, ClipboardCopying {
    private(set) var openedURLs: [URL] = []
    private(set) var copiedStrings: [String] = []

    func openExternalURL(_ url: URL) async throws {
        openedURLs.append(url)
    }

    func copyString(_ value: String) async {
        copiedStrings.append(value)
    }
}

@Suite("AuthCoordinator Tests")
struct AuthCoordinatorTests {
    @Test("Device flow honors slow_down backoff, saves session, and exposes copy/open helpers")
    func deviceFlowWithSlowDown() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let challenge = DeviceCodeChallenge(
            deviceCode: "dev-1",
            userCode: "ABCD-EFGH",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: now.addingTimeInterval(900),
            pollIntervalSeconds: 5
        )
        let authClient = MockAuthClient(
            challenge: challenge,
            pollQueue: [
                .authorizationPending,
                .slowDown(additionalSeconds: 5),
                .authorized(accessToken: "test-access-token", scopes: ["repo", "notifications", "read:org"]),
            ],
            userToReturn: AuthenticatedUserResult(
                user: AuthenticatedUser(login: "abraham", displayName: "Abraham"),
                grantedScopes: ["repo", "notifications", "read:org"]
            ),
            orgsToReturn: [WorkspaceSummary(scope: .organization(login: "acme-org"))]
        )

        let tokenStore = InMemoryTokenStore()
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let blobStore = InMemoryArtifactBlobStore()
        let sysIO = RecordingSystemIO()
        let sleeper = RecordingSleep()

        let coordinator = AuthCoordinator(
            authClient: authClient,
            tokenStore: tokenStore,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: blobStore,
            activityLogStore: userDB,
            urlOpener: sysIO,
            clipboardCopier: sysIO,
            sleep: { try await sleeper.sleep($0) },
            now: { now }
        )

        let boot = await coordinator.bootstrap()
        #expect(boot.state == .signedOut)

        await coordinator.startDeviceSignIn()
        await coordinator.waitForPollingCompletion()

        #expect(await coordinator.currentState() == .signedIn(AuthenticatedUser(login: "abraham", displayName: "Abraham")))
        #expect(await sleeper.recordedIntervals == [5, 5, 10])
        let storedSession = try await tokenStore.loadSession()
        #expect(storedSession?.user.login == "abraham")
        let savedWorkspaces = try await cacheDB.loadWorkspaces()
        #expect(savedWorkspaces.map(\.scope.ownerLogin) == ["abraham", "acme-org"])
    }

    @Test("Mid-session 401 is non-destructive for same user, and account switch purges all cached data")
    func nonDestructiveReauthAndAccountSwitchWipe() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let challenge = DeviceCodeChallenge(
            deviceCode: "dev-2",
            userCode: "ZZZZ-YYYY",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: now.addingTimeInterval(900),
            pollIntervalSeconds: 1
        )
        let abrahamUser = AuthenticatedUser(login: "abraham")
        let authClient = MockAuthClient(
            challenge: challenge,
            pollQueue: [.authorized(accessToken: "test-refreshed-token", scopes: ["repo"])],
            userToReturn: AuthenticatedUserResult(user: abrahamUser, grantedScopes: ["repo"])
        )

        let tokenStore = InMemoryTokenStore(
            initialSession: AuthSession(accessToken: "test-old-token", user: abrahamUser, scopes: ["repo"], createdAt: now)
        )
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let blobStore = InMemoryArtifactBlobStore()
        let sysIO = RecordingSystemIO()

        // Seed cached entity + durable snooze for @abraham.
        let personalScope = WorkspaceScope.personal(ownerLogin: "abraham")
        let cachedTask = TaskItem(
            canonicalID: TaskCanonicalID("issue:abraham/right-meow#42"),
            repoOwner: "abraham",
            repoName: "right-meow",
            kind: .issue,
            number: 42,
            title: "Cached item",
            url: URL(string: "https://github.com/abraham/right-meow/issues/42")!,
            authorLogin: "abraham",
            sources: [.assignedIssue],
            updatedAt: now
        )
        try await cacheDB.applySourceSync(
            accountLogin: "abraham",
            scope: personalScope,
            sourceKind: .assignedIssue,
            items: [cachedTask],
            syncMeta: SourceSyncMetadata(attemptedAt: now, succeededAt: now)
        )
        try await userDB.snooze(
            canonicalID: cachedTask.canonicalID,
            scope: personalScope,
            title: cachedTask.title,
            until: now.addingTimeInterval(3600),
            now: now
        )
        let blobKey = try await blobStore.writeBlob(Data("secret body".utf8), kind: .markdownBody, contentType: "text/markdown", ttl: 3600, now: now)

        let coordinator = AuthCoordinator(
            authClient: authClient,
            tokenStore: tokenStore,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: blobStore,
            activityLogStore: userDB,
            urlOpener: sysIO,
            clipboardCopier: sysIO,
            sleep: { _ in },
            now: { now }
        )
        _ = await coordinator.bootstrap()

        // 1. Trigger mid-session 401 -> snooze AND cache remain intact.
        await coordinator.handleUnauthorized(reason: .tokenExpiredOrRevoked)
        #expect(await coordinator.currentState() == .reauthenticationRequired(previousUser: abrahamUser, reason: .tokenExpiredOrRevoked))
        #expect(try await userDB.activeSnoozes(scope: personalScope, now: now).count == 1)
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: personalScope).items.count == 1)

        // 2. Re-authenticate as SAME user (@abraham) -> cached items survive!
        await coordinator.startDeviceSignIn()
        await coordinator.waitForPollingCompletion()
        #expect(await coordinator.currentState() == .signedIn(abrahamUser))
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: personalScope).items.count == 1)
        #expect(try await blobStore.readBlob(key: blobKey, now: now) != nil)

        // 3. Trigger 401 and sign in as DIFFERENT user (@octocat) -> cache & blobs are wiped!
        let octocat = AuthenticatedUser(login: "octocat")
        await authClient.setNextSignIn(
            user: AuthenticatedUserResult(user: octocat, grantedScopes: ["repo"]),
            pollQueue: [.authorized(accessToken: "test-octocat-token", scopes: ["repo"])]
        )
        await coordinator.handleUnauthorized(reason: .tokenExpiredOrRevoked)
        await coordinator.startDeviceSignIn()
        await coordinator.waitForPollingCompletion()

        #expect(await coordinator.currentState() == .signedIn(octocat))
        #expect(try await cacheDB.loadWorkspaceSnapshot(scope: personalScope).items.isEmpty)
        #expect(try await blobStore.readBlob(key: blobKey, now: now) == nil)
    }
}
