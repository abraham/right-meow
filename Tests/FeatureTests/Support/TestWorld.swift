public import Foundation
import Domain
public import GitHubAPI
public import Storage
public import TestSupport
import AI
public import AppCore

public actor SpySystemIO: URLOpening, ClipboardCopying {
    public private(set) var openedURLs: [URL] = []
    public private(set) var copiedStrings: [String] = []

    public init() {}

    public func openExternalURL(_ url: URL) async throws {
        openedURLs.append(url)
    }

    public func copyString(_ value: String) async {
        copiedStrings.append(value)
    }
}

public actor SnapshotHistory {
    public private(set) var snapshots: [AppCoreSnapshot] = []
    public func append(_ snapshot: AppCoreSnapshot) {
        snapshots.append(snapshot)
    }
}

/// Fresh, isolated full-stack vertical slice (`AppContainer` + `:memory:` GRDB `Storage` + `ScenarioHTTPTransport` + `TestClock`)
/// instantiated per Cucumber scenario.
public final class TestWorld: Sendable {
    public let clock: TestClock
    public let transport: ScenarioHTTPTransport
    public let cacheDB: GitHubCacheDatabase
    public let userDB: UserStateDatabase
    public let blobStore: InMemoryArtifactBlobStore
    public let preferencesStore: UserDefaultsPreferencesStore
    public let tokenStore: InMemoryTokenStore
    public let systemIO: SpySystemIO
    public let githubClient: GitHubClient
    public let container: AppContainer
    public let history: SnapshotHistory

    private init(
        clock: TestClock,
        transport: ScenarioHTTPTransport,
        cacheDB: GitHubCacheDatabase,
        userDB: UserStateDatabase,
        blobStore: InMemoryArtifactBlobStore,
        preferencesStore: UserDefaultsPreferencesStore,
        tokenStore: InMemoryTokenStore,
        systemIO: SpySystemIO,
        githubClient: GitHubClient,
        container: AppContainer,
        history: SnapshotHistory
    ) {
        self.clock = clock
        self.transport = transport
        self.cacheDB = cacheDB
        self.userDB = userDB
        self.blobStore = blobStore
        self.preferencesStore = preferencesStore
        self.tokenStore = tokenStore
        self.systemIO = systemIO
        self.githubClient = githubClient
        self.container = container
        self.history = history
    }

    public static func create() async throws -> TestWorld {
        let clock = TestClock()
        let transport = ScenarioHTTPTransport()
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true, maxActivityEntries: 500) }.value
        let blobStore = InMemoryArtifactBlobStore()
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.cucumber.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let tokenStore = InMemoryTokenStore()
        let systemIO = SpySystemIO()
        let history = SnapshotHistory()

        let rateLimitTracker = RateLimitTracker()
        let executor = GitHubRequestExecutor(
            transport: transport,
            rateLimitTracker: rateLimitTracker,
            tokenProvider: { try? await tokenStore.loadSession()?.accessToken },
            sleep: { _ in },
            now: { clock.now() }
        )
        let authClient = GitHubAuthClient(transport: transport, clientID: "cucumber-client")
        let syncClient = GitHubSyncClient(executor: executor, now: { clock.now() })
        let actionClient = GitHubActionClient(executor: executor, now: { clock.now() })
        let githubClient = GitHubClient(
            transport: transport,
            clientID: "cucumber-client",
            tokenProvider: { try? await tokenStore.loadSession()?.accessToken },
            rateLimitTracker: rateLimitTracker
        )

        let container = AppContainer(
            configuration: AppConfiguration(
                oauthClientID: "cucumber-client",
                isUITesting: true,
                enableBackgroundPolling: false
            ),
            authClient: authClient,
            syncClient: syncClient,
            actionClient: actionClient,
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: blobStore,
            userStateStore: userDB,
            preferencesStore: prefs,
            activityLogStore: userDB,
            tokenStore: tokenStore,
            urlOpener: systemIO,
            clipboardCopier: systemIO,
            prioritizer: RuleBasedPrioritizer(),
            aiPipeline: DisabledAIPipeline(),
            sleep: { _ in },
            now: { clock.now() },
            onStateChange: { snapshot in
                await history.append(snapshot)
            }
        )

        return TestWorld(
            clock: clock,
            transport: transport,
            cacheDB: cacheDB,
            userDB: userDB,
            blobStore: blobStore,
            preferencesStore: prefs,
            tokenStore: tokenStore,
            systemIO: systemIO,
            githubClient: githubClient,
            container: container,
            history: history
        )
    }

    public func tearDown() async {
        await container.shutdown()
        await preferencesStore.resetToDefaults()
    }
}
