import Foundation
import Testing
import Domain
import GitHubAPI
import Storage
import TestSupport
import AI
import AppCore

private struct NoOpHTTPTransport: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        HTTPResponse(statusCode: 200)
    }
}

private struct SpyURLOpener: URLOpening {
    func openExternalURL(_ url: URL) async throws {}
}

private struct SpyClipboard: ClipboardCopying {
    func copyString(_ value: String) async {}
}

@Suite("AppCore Scaffold Tests")
struct AppCoreScaffoldTests {
    @Test("AppContainer bootstraps signedOut when no token is stored and toggles sidebar")
    func containerStartsAndTogglesSidebar() async throws {
        let cacheDB = try await Task.detached { try GitHubCacheDatabase(inMemory: true) }.value
        let suite = "com.abraham.right-meow.appcore.\(UUID().uuidString)"
        let prefs = UserDefaultsPreferencesStore(suiteName: suite)
        await prefs.resetToDefaults()

        let github = GitHubClient(transport: NoOpHTTPTransport(), clientID: "test")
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
            urlOpener: SpyURLOpener(),
            clipboardCopier: SpyClipboard(),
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
