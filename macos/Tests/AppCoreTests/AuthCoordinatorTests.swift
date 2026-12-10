import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

private actor MockAuthClient: GitHubAuthProviding {
    var challenge: DeviceCodeChallenge
    var pollResults: [Result<DeviceTokenPollResult, any Error>]
    var userToReturn: AuthenticatedUserResult
    var orgsResult: Result<[WorkspaceSummary], any Error>

    init(
        challenge: DeviceCodeChallenge,
        pollQueue: [DeviceTokenPollResult],
        userToReturn: AuthenticatedUserResult,
        orgsToReturn: [WorkspaceSummary] = []
    ) {
        self.challenge = challenge
        self.pollResults = pollQueue.map { .success($0) }
        self.userToReturn = userToReturn
        self.orgsResult = .success(orgsToReturn)
    }

    init(
        challenge: DeviceCodeChallenge,
        pollResults: [Result<DeviceTokenPollResult, any Error>],
        userToReturn: AuthenticatedUserResult,
        orgsResult: Result<[WorkspaceSummary], any Error> = .success([])
    ) {
        self.challenge = challenge
        self.pollResults = pollResults
        self.userToReturn = userToReturn
        self.orgsResult = orgsResult
    }

    func setNextSignIn(user: AuthenticatedUserResult, pollQueue: [DeviceTokenPollResult]) {
        self.userToReturn = user
        self.pollResults = pollQueue.map { .success($0) }
    }

    func setOrgsResult(_ result: Result<[WorkspaceSummary], any Error>) {
        self.orgsResult = result
    }

    var userFetchError: (any Error)?
    private(set) var fetchedUserTokens: [String] = []

    func setUserFetchError(_ error: (any Error)?) {
        self.userFetchError = error
    }

    func requestDeviceCode(scopes: [String]) async throws -> DeviceCodeChallenge {
        challenge
    }

    func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult {
        guard !pollResults.isEmpty else { return .expiredToken }
        return try pollResults.removeFirst().get()
    }

    func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult {
        fetchedUserTokens.append(token)
        if let userFetchError {
            throw userFetchError
        }
        return userToReturn
    }

    func fetchOrganizations(token: String) async throws -> [WorkspaceSummary] {
        try orgsResult.get()
    }
}

private actor RecordingSleep {
    private(set) var recordedIntervals: [TimeInterval] = []
    func sleep(_ seconds: TimeInterval) async throws {
        recordedIntervals.append(seconds)
    }
}

private struct PurgeFailure: Error {}

/// Blob store whose `purgeAll()` fails, to exercise privacy-critical purge paths.
private actor PurgeFailingBlobStore: ArtifactBlobStore {
    private(set) var purgeAttempts = 0

    func readBlob(key: String, now: Date) async throws -> Data? { nil }
    func writeBlob(_ data: Data, kind: ArtifactKind, contentType: String, ttl: TimeInterval, now: Date) async throws
        -> String
    {
        UUID().uuidString
    }
    func enforceSizeLimit(maxBytes: Int) async throws {}
    func purgeAll() async throws {
        purgeAttempts += 1
        throw PurgeFailure()
    }
}

@Suite("AuthCoordinator Tests")
struct AuthCoordinatorTests {
    @Test(
        "Account switch stops before saving the new token, and sign-out keeps the user signed in, when cached data can't be purged"
    )
    func purgeFailuresAreNotSilent() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let abraham = AuthenticatedUser(login: "abraham")
        let challenge = DeviceCodeChallenge(
            deviceCode: "dev-3",
            userCode: "PURG-EFAIL",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: now.addingTimeInterval(900),
            pollIntervalSeconds: 1
        )
        let authClient = MockAuthClient(
            challenge: challenge,
            pollQueue: [.authorized(accessToken: "test-octocat-token", scopes: ["repo"])],
            userToReturn: AuthenticatedUserResult(user: AuthenticatedUser(login: "octocat"), grantedScopes: ["repo"])
        )
        let tokenStore = InMemoryTokenStore(
            initialSession: AuthSession(
                accessToken: "test-abraham-token", user: abraham, scopes: ["repo"], createdAt: now)
        )
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let blobStore = PurgeFailingBlobStore()
        let sysIO = RecordingSystemIO()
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

        // Sign-out: purge fails -> throws, user stays signed in, token is kept.
        await #expect(throws: LocalDataRemovalError.self) {
            try await coordinator.signOut()
        }
        #expect(await coordinator.currentState() == .signedIn(abraham))
        #expect(try await tokenStore.loadSession()?.user.login == "abraham")

        // Account switch to @octocat: purge fails -> sign-in stops visibly and @octocat's token is never saved.
        await coordinator.handleUnauthorized(reason: .tokenExpiredOrRevoked)
        await coordinator.startDeviceSignIn()
        await coordinator.waitForPollingCompletion()

        guard case .verifyingDevice(_, .failed(let message)) = await coordinator.currentState() else {
            Issue.record("Expected device flow to fail visibly, got \(await coordinator.currentState())")
            return
        }
        #expect(message.contains("previous account"))
        #expect(try await tokenStore.loadSession()?.user.login == "abraham")
        #expect(await blobStore.purgeAttempts == 2)
        let errors = try await userDB.recentEntries(filter: .errors, limit: 10)
        #expect(errors.contains { $0.endpointOrAction == "AuthCoordinator.accountSwitch" })
    }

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

        #expect(
            await coordinator.currentState() == .signedIn(AuthenticatedUser(login: "abraham", displayName: "Abraham")))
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
            initialSession: AuthSession(
                accessToken: "test-old-token", user: abrahamUser, scopes: ["repo"], createdAt: now)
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
        let blobKey = try await blobStore.writeBlob(
            Data("secret body".utf8), kind: .markdownBody, contentType: "text/markdown", ttl: 3600, now: now)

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
        #expect(
            await coordinator.currentState()
                == .reauthenticationRequired(previousUser: abrahamUser, reason: .tokenExpiredOrRevoked))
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

    @Test(
        "validateStoredSession preserves cached organization workspaces when fetchOrganizations fails transiently and keeps SSO status when orgs refresh"
    )
    func validateStoredSessionPreservesCachedOrgsOnTransientFailure() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let abraham = AuthenticatedUser(login: "abraham", displayName: "Abraham")
        let personal = WorkspaceSummary(scope: .personal(ownerLogin: "abraham"), displayName: "Abraham")
        let acme = WorkspaceSummary(
            scope: .organization(login: "acme-org"), displayName: "acme-org", queuedCount: 3, ssoStatus: .ssoRequired)
        let challenge = DeviceCodeChallenge(
            deviceCode: "dev-val",
            userCode: "AAAA-BBBB",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: now.addingTimeInterval(900),
            pollIntervalSeconds: 5
        )
        let authClient = MockAuthClient(
            challenge: challenge,
            pollResults: [],
            userToReturn: AuthenticatedUserResult(
                user: AuthenticatedUser(login: "abraham", displayName: "Abraham Updated"),
                grantedScopes: ["repo", "notifications", "read:org"]
            ),
            orgsResult: .failure(GitHubAPIError.serverError(statusCode: 503, message: "Service Unavailable"))
        )

        let tokenStore = InMemoryTokenStore(
            initialSession: AuthSession(
                accessToken: "test-token", user: abraham, scopes: ["repo"], createdAt: now)
        )
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        try await cacheDB.saveWorkspaces([personal, acme], syncedAt: now)
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let blobStore = InMemoryArtifactBlobStore()
        let sysIO = RecordingSystemIO()

        actor OutcomeRecorder {
            private(set) var latest: AuthOutcome?
            func record(_ outcome: AuthOutcome) { latest = outcome }
        }
        let recorder = OutcomeRecorder()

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
            now: { now },
            observer: { await recorder.record($0) }
        )
        _ = await coordinator.bootstrap()

        // 1. Transient 503 on `/user/orgs` must keep cached `acme-org` (and its `.ssoRequired` status) intact.
        await coordinator.validateStoredSession()
        let cachedAfterError = try await cacheDB.loadWorkspaces()
        #expect(cachedAfterError.map(\.scope.ownerLogin) == ["abraham", "acme-org"])
        #expect(cachedAfterError.first { $0.scope == acme.scope }?.ssoStatus == .ssoRequired)
        let outcomeAfterError = try #require(await recorder.latest)
        #expect(outcomeAfterError.workspaces.map(\.scope.ownerLogin) == ["abraham", "acme-org"])
        #expect(outcomeAfterError.workspaces.first { $0.scope == acme.scope }?.ssoStatus == .ssoRequired)

        // 2. When `/user/orgs` succeeds later, existing cached `ssoStatus` is preserved while new orgs are added.
        let beta = WorkspaceSummary(scope: .organization(login: "beta-org"), displayName: "beta-org")
        await authClient.setOrgsResult(
            .success([
                WorkspaceSummary(scope: .organization(login: "acme-org"), displayName: "acme-org"),
                beta,
            ])
        )
        await coordinator.validateStoredSession()
        let cachedAfterRecovery = try await cacheDB.loadWorkspaces()
        #expect(cachedAfterRecovery.map(\.scope.ownerLogin) == ["abraham", "acme-org", "beta-org"])
        #expect(cachedAfterRecovery.first { $0.scope == acme.scope }?.ssoStatus == .ssoRequired)
        #expect(cachedAfterRecovery.first { $0.scope == beta.scope }?.ssoStatus == .ok)
    }

    @Test(
        "Device Flow polling retries transient network/5xx errors until authorized or expired, while failing immediately on permanent errors"
    )
    func devicePollingRetriesTransientErrorsUntilExpires() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = TestClock(start)
        let abraham = AuthenticatedUser(login: "abraham")
        let challenge = DeviceCodeChallenge(
            deviceCode: "dev-retry",
            userCode: "RETRY-1234",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: start.addingTimeInterval(30),
            pollIntervalSeconds: 5
        )

        // 1. Transient network + 503 blips keep polling and succeed when GitHub recovers.
        let recoveringClient = MockAuthClient(
            challenge: challenge,
            pollResults: [
                .failure(GitHubAPIError.network(code: URLError.timedOut.rawValue, message: "Timed out")),
                .failure(GitHubAPIError.serverError(statusCode: 503, message: "Service Unavailable")),
                .success(.authorized(accessToken: "recovered-token", scopes: ["repo"])),
            ],
            userToReturn: AuthenticatedUserResult(user: abraham, grantedScopes: ["repo"])
        )
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let sysIO = RecordingSystemIO()
        let coordinator = AuthCoordinator(
            authClient: recoveringClient,
            tokenStore: InMemoryTokenStore(),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            activityLogStore: userDB,
            urlOpener: sysIO,
            clipboardCopier: sysIO,
            sleep: { seconds in clock.advance(by: seconds) },
            now: { clock.now() }
        )

        await coordinator.startDeviceSignIn()
        await coordinator.waitForPollingCompletion()
        #expect(await coordinator.currentState() == .signedIn(abraham))

        // 2. Sustained transient 502 errors keep polling until `expiresAt`, then transition to `.expired`.
        let clock2 = TestClock(start)
        let expiringClient = MockAuthClient(
            challenge: challenge,
            pollResults: Array(
                repeating: .failure(GitHubAPIError.serverError(statusCode: 502, message: "Bad Gateway")),
                count: 10
            ),
            userToReturn: AuthenticatedUserResult(user: abraham, grantedScopes: ["repo"])
        )
        let expiringCoordinator = AuthCoordinator(
            authClient: expiringClient,
            tokenStore: InMemoryTokenStore(),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            activityLogStore: userDB,
            urlOpener: sysIO,
            clipboardCopier: sysIO,
            sleep: { seconds in clock2.advance(by: seconds) },
            now: { clock2.now() }
        )
        await expiringCoordinator.startDeviceSignIn()
        await expiringCoordinator.waitForPollingCompletion()
        #expect(await expiringCoordinator.currentState() == .verifyingDevice(challenge, pollStatus: .expired))

        // 3. Permanent error (.forbidden) still fails immediately instead of looping.
        let clock3 = TestClock(start)
        let permanentClient = MockAuthClient(
            challenge: challenge,
            pollResults: [
                .failure(GitHubAPIError.forbidden(message: "incorrect_client_credentials", missingScope: nil))
            ],
            userToReturn: AuthenticatedUserResult(user: abraham, grantedScopes: ["repo"])
        )
        let permanentCoordinator = AuthCoordinator(
            authClient: permanentClient,
            tokenStore: InMemoryTokenStore(),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            activityLogStore: userDB,
            urlOpener: sysIO,
            clipboardCopier: sysIO,
            sleep: { seconds in clock3.advance(by: seconds) },
            now: { clock3.now() }
        )
        await permanentCoordinator.startDeviceSignIn()
        await permanentCoordinator.waitForPollingCompletion()
        guard case .verifyingDevice(_, .failed(let message)) = await permanentCoordinator.currentState() else {
            Issue.record("Expected immediate .failed on permanent poll error")
            return
        }
        #expect(message.contains("incorrect_client_credentials"))
        #expect(clock3.now() == start.addingTimeInterval(5))
    }

    @Test(
        "Bring-your-own-token sign-in verifies the trimmed token, saves it with GitHub's scopes, and warns on missing scopes"
    )
    func customTokenSignIn() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let user = AuthenticatedUser(login: "abraham")
        let authClient = MockAuthClient(
            challenge: DeviceCodeChallenge(
                deviceCode: "unused",
                userCode: "UNUSED",
                verificationURI: URL(string: "https://github.com/login/device")!,
                expiresAt: now,
                pollIntervalSeconds: 5
            ),
            pollQueue: [],
            userToReturn: AuthenticatedUserResult(user: user, grantedScopes: ["repo", "read:org", "gist"]),
            orgsToReturn: [WorkspaceSummary(scope: .organization(login: "acme-org"))]
        )
        await authClient.setUserFetchError(GitHubAPIError.unauthorized(message: "Bad credentials"))
        let tokenStore = InMemoryTokenStore()
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true) }.value
        let sysIO = RecordingSystemIO()
        let coordinator = AuthCoordinator(
            authClient: authClient,
            tokenStore: tokenStore,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            activityLogStore: userDB,
            urlOpener: sysIO,
            clipboardCopier: sysIO,
            sleep: { _ in },
            now: { now }
        )
        _ = await coordinator.bootstrap()

        // A rejected token is never saved and leaves the user signed out.
        do {
            try await coordinator.signInWithToken("gho_revoked")
            Issue.record("Expected a rejected token to throw")
        } catch {
            #expect(error.message.contains("rejected"))
        }
        #expect(await coordinator.currentState() == .signedOut)
        #expect(try await tokenStore.loadSession() == nil)

        await authClient.setUserFetchError(nil)
        try await coordinator.signInWithToken("  gho_valid\n")

        #expect(await authClient.fetchedUserTokens.last == "gho_valid")
        #expect(await coordinator.currentState() == .signedIn(user))
        let session = try #require(try await tokenStore.loadSession())
        #expect(session.accessToken == "gho_valid")
        #expect(session.scopes == ["repo", "read:org", "gist"])
        #expect(try await cacheDB.loadWorkspaces().map(\.scope.ownerLogin) == ["abraham", "acme-org"])
        let entries = try await userDB.recentEntries(filter: .all, limit: 10)
        #expect(entries.contains { $0.summary == "Token is missing scopes: notifications, read:project" })
    }

    @Test("Missing-scope check accepts broader scopes that imply the requested ones")
    func missingRequestedScopesHonorsImpliedScopes() {
        #expect(
            AuthCoordinator.missingRequestedScopes(granted: ["repo", "notifications", "admin:org", "project"]).isEmpty)
        #expect(
            AuthCoordinator.missingRequestedScopes(granted: [])
                == ["repo", "notifications", "read:org", "read:project"])
    }
}
