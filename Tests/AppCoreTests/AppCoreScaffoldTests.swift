import AI
import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

@Suite("AppCore Scaffold Tests")
struct AppCoreScaffoldTests {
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
}
