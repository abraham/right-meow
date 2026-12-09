import AI
package import AppCore
import Domain
import Foundation
package import GitHubAPI
package import Storage
package import TestSupport

package actor SnapshotHistory {
    package private(set) var snapshots: [AppCoreSnapshot] = []
    package func append(_ snapshot: AppCoreSnapshot) {
        snapshots.append(snapshot)
    }
}

/// Fresh, isolated full-stack vertical slice (`AppContainer` + `:memory:` GRDB `Storage` + `ScenarioHTTPTransport` + `TestClock`)
/// instantiated per Cucumber scenario.
package final class TestWorld: Sendable {
    package let clock: TestClock
    package let transport: ScenarioHTTPTransport
    package let cacheDB: GitHubCacheDatabase
    package let userDB: UserStateDatabase
    package let blobStore: InMemoryArtifactBlobStore
    package let preferencesStore: UserDefaultsPreferencesStore
    package let tokenStore: InMemoryTokenStore
    package let systemIO: RecordingSystemIO
    package let githubClient: GitHubClient
    package let container: AppContainer
    package let history: SnapshotHistory

    private init(
        clock: TestClock,
        transport: ScenarioHTTPTransport,
        cacheDB: GitHubCacheDatabase,
        userDB: UserStateDatabase,
        blobStore: InMemoryArtifactBlobStore,
        preferencesStore: UserDefaultsPreferencesStore,
        tokenStore: InMemoryTokenStore,
        systemIO: RecordingSystemIO,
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

    package static func create() async throws -> TestWorld {
        let clock = TestClock()
        let transport = ScenarioHTTPTransport()
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let userDB = try await Task.detached { try UserStateDatabase(inMemory: true, maxActivityEntries: 500) }.value
        let blobStore = InMemoryArtifactBlobStore()
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.cucumber.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let tokenStore = InMemoryTokenStore()
        let systemIO = RecordingSystemIO()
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

    package func tearDown() async {
        await container.shutdown()
        await preferencesStore.resetToDefaults()
    }
}
