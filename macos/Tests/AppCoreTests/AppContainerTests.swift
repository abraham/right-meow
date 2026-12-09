import AI
import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

private struct BrowserUnavailable: Error {}

private struct FailingURLOpener: URLOpening {
    func openExternalURL(_ url: URL) async throws {
        throw BrowserUnavailable()
    }
}

/// Device Flow that authorizes on the first poll; the test holds polling with a gated `sleep`.
private struct AuthorizingAuthClient: GitHubAuthProviding {
    let challenge: DeviceCodeChallenge

    func requestDeviceCode(scopes: [String]) async throws -> DeviceCodeChallenge { challenge }
    func pollDeviceTokenOnce(deviceCode: String) async throws -> DeviceTokenPollResult {
        .authorized(accessToken: "test-token", scopes: ["repo"])
    }
    func fetchAuthenticatedUser(token: String) async throws -> AuthenticatedUserResult {
        AuthenticatedUserResult(user: AuthenticatedUser(login: "abraham"), grantedScopes: ["repo"])
    }
    func fetchOrganizations(token: String) async throws -> [WorkspaceSummary] { [] }
}

private actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters.removeAll()
    }
}

@Suite("AppContainer")
struct AppContainerTests {
    @Test("AppContainer bootstraps signedOut when no token is stored and toggles sidebar")
    func containerStartsAndTogglesSidebar() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let suite = "com.abraham.right-meow.appcore.\(UUID().uuidString)"
        let prefs = UserDefaultsPreferencesStore(suiteName: suite)
        await prefs.resetToDefaults()

        let github = GitHubClient(transport: FakeHTTPTransport(), clientID: "test")
        let container = AppContainer(
            configuration: AppConfiguration(oauthClientID: "test"),
            authClient: github,
            syncClient: github,
            actionClient: github,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            userStateStore: InMemoryUserStateStore(),
            preferencesStore: prefs,
            activityLogStore: InMemoryActivityLogStore(),
            tokenStore: InMemoryTokenStore(),
            urlOpener: RecordingSystemIO(),
            clipboardCopier: RecordingSystemIO(),
            aiPipeline: DisabledAIPipeline()
        )

        await container.start()
        let initial = await container.snapshot()
        #expect(initial.auth == .signedOut)
        #expect(!initial.activity.isVisible)

        await container.handle(.toggleSidebar)
        let toggled = await container.snapshot()
        #expect(toggled.activity.isVisible)

        await prefs.resetToDefaults()
    }

    @Test("Signed-out snapshots keep stored preferences, and action updates keep the Activity Log warning count")
    func stateUpdatesPreserveUnrelatedFields() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let suite = "com.abraham.right-meow.appcore.\(UUID().uuidString)"
        let prefs = UserDefaultsPreferencesStore(suiteName: suite)
        await prefs.resetToDefaults()
        _ = await prefs.update { $0.animationsEnabled = false }
        let activityLog = InMemoryActivityLogStore()
        await activityLog.append(
            ActivityEntry(
                category: .api,
                summary: "GET /notifications rate-limited",
                endpointOrAction: "GET /notifications",
                outcome: .warning
            )
        )

        let github = GitHubClient(transport: FakeHTTPTransport(), clientID: "test")
        let container = AppContainer(
            configuration: AppConfiguration(oauthClientID: "test"),
            authClient: github,
            syncClient: github,
            actionClient: github,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            userStateStore: InMemoryUserStateStore(),
            preferencesStore: prefs,
            activityLogStore: activityLog,
            tokenStore: InMemoryTokenStore(),
            urlOpener: RecordingSystemIO(),
            clipboardCopier: RecordingSystemIO(),
            aiPipeline: DisabledAIPipeline()
        )

        await container.start()
        let signedOut = await container.snapshot()
        #expect(signedOut.auth == .signedOut)
        #expect(signedOut.preferences.animationsEnabled == false)
        #expect(signedOut.activity.warningOrErrorCount == 1)

        await container.handle(.resetActionState)
        let afterAction = await container.snapshot()
        #expect(afterAction.activity.warningOrErrorCount == 1)
        #expect(afterAction.activity.totalEntryCount == 1)

        await prefs.resetToDefaults()
    }

    @Test("A browser that can't open the verification page is reported on the device screen and cleared on sign-in")
    func verificationPageOpenFailure() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.appcore.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let challenge = DeviceCodeChallenge(
            deviceCode: "dev-1",
            userCode: "WDJB-MJHT",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: Date().addingTimeInterval(900),
            pollIntervalSeconds: 5
        )
        let clipboard = RecordingSystemIO()
        let activityLog = InMemoryActivityLogStore()
        let pollGate = Gate()
        let github = GitHubClient(transport: FakeHTTPTransport(), clientID: "test")
        let container = AppContainer(
            configuration: AppConfiguration(oauthClientID: "test", enableBackgroundPolling: false),
            authClient: AuthorizingAuthClient(challenge: challenge),
            syncClient: StubGitHubSyncClient(),
            actionClient: github,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            userStateStore: InMemoryUserStateStore(),
            preferencesStore: prefs,
            activityLogStore: activityLog,
            tokenStore: InMemoryTokenStore(),
            urlOpener: FailingURLOpener(),
            clipboardCopier: clipboard,
            aiPipeline: DisabledAIPipeline(),
            sleep: { _ in await pollGate.wait() }
        )
        await container.start()
        await container.handle(.startDeviceSignIn)

        await container.handle(.openDeviceVerificationPage)
        let failed = await container.snapshot()
        guard case .failed(let error, _) = failed.action else {
            Issue.record("Expected a visible failure, got \(failed.action)")
            return
        }
        #expect(error.message.contains("Couldn't open your browser"))
        #expect(error.message.contains("https://github.com/login/device"))
        #expect(await clipboard.copiedStrings == ["WDJB-MJHT"])
        let errors = try await activityLog.recentEntries(filter: .errors, limit: 10)
        #expect(errors.contains { $0.endpointOrAction == "Local.openURL" && $0.category == .auth })

        await pollGate.open()
        await container.waitForAuthPolling()
        let signedIn = await container.snapshot()
        #expect(signedIn.auth == .signedIn(AuthenticatedUser(login: "abraham")))
        #expect(signedIn.action == .idle)

        await prefs.resetToDefaults()
    }
}
