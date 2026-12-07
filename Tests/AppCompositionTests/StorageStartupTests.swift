import Foundation
import Testing
import Domain
import GitHubAPI
import Storage
import AppCore
import UI
import TestSupport
@testable import AppComposition

private struct OKTransport: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        HTTPResponse(statusCode: 200)
    }
}

private struct NoOpSystemIO: URLOpening, ClipboardCopying {
    func openExternalURL(_ url: URL) async throws {}
    func copyString(_ value: String) async {}
}

private actor FlakyStorage {
    private(set) var attempts = 0
    private let failuresBeforeSuccess: Int

    init(failuresBeforeSuccess: Int) {
        self.failuresBeforeSuccess = failuresBeforeSuccess
    }

    func makeDependencies(preferencesSuite: String) throws -> AppDependencies {
        attempts += 1
        guard attempts > failuresBeforeSuccess else {
            throw StorageStartupError(
                component: .userState,
                location: URL(fileURLWithPath: "/tmp/RightMeow/user-state.sqlite"),
                reason: "disk I/O error"
            )
        }
        let cacheDB = try GitHubCacheDatabase(inMemory: true)
        let userDB = try UserStateDatabase(inMemory: true)
        return AppDependencies(
            configuration: AppConfiguration(oauthClientID: "test", enableBackgroundPolling: false),
            transport: OKTransport(),
            cacheStore: cacheDB,
            validatorStore: cacheDB,
            blobStore: InMemoryArtifactBlobStore(),
            userStateStore: userDB,
            activityLogStore: userDB,
            tokenStore: InMemoryTokenStore(),
            preferencesStore: UserDefaultsPreferencesStore(suiteName: preferencesSuite),
            urlOpener: NoOpSystemIO(),
            clipboardCopier: NoOpSystemIO()
        )
    }
}

@MainActor
private func waitUntil(_ description: String, _ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<500 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for \(description)")
}

@Suite("Storage startup")
struct StorageStartupTests {
    @Test("Production dependencies report which store failed instead of falling back to memory")
    func productionReportsFailedStore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rm-startup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // A plain file where the user-state folder should be makes the database impossible to create.
        let blocker = root.appendingPathComponent("ApplicationSupport")
        try Data().write(to: blocker)
        let paths = StoragePaths.temporary(root: root)

        let result = await Task.detached { () -> StorageStartupError? in
            do {
                _ = try AppDependencies.production(paths: paths, environment: [:], bundleClientID: nil)
                return nil
            } catch {
                return error as? StorageStartupError
            }
        }.value

        let error = try #require(result)
        #expect(error.component == .userState)
        #expect(error.location == paths.userStateDatabaseURL)
    }

    @Test("Storage failures map to recovery copy that names the data and the folder to inspect")
    func storageFailureDisplay() {
        let display = StartupFailureDisplay(
            StorageStartupError(
                component: .githubCache,
                location: URL(fileURLWithPath: "/Users/me/Library/Caches/RightMeow/github-cache.sqlite"),
                reason: "SQLite error 13: database or disk is full"
            )
        )
        #expect(display.title == "Right Meow can't open its data")
        #expect(display.message.contains("GitHub cache"))
        #expect(display.message.contains("Nothing has been deleted"))
        #expect(display.technicalDetail.contains("database or disk is full"))
        #expect(display.dataFolderURL?.path == "/Users/me/Library/Caches/RightMeow")
    }

    @Test("Bridge shows the recovery screen, retries on request, and replays intents sent while startup was failing")
    @MainActor
    func bridgeRetriesStartup() async throws {
        let suite = "com.abraham.right-meow.startup.\(UUID().uuidString)"
        let storage = FlakyStorage(failuresBeforeSuccess: 1)
        let bridge = AppCoreBridge()
        let store = AppUIStore { intent in bridge.enqueue(intent) }

        await bridge.start(attaching: store) {
            try await storage.makeDependencies(preferencesSuite: suite)
        }

        let failure = try #require(store.startupFailure)
        #expect(failure.message.contains("snoozes and activity history"))
        #expect(store.auth == .unknown)

        store.send(.toggleSidebar)
        store.send(.retryStartup)
        #expect(store.isRetryingStartup)

        try await waitUntil("startup to recover") { store.startupFailure == nil && store.auth == .signedOut }
        try await waitUntil("buffered sidebar toggle") { store.activityLog.isVisible }
        #expect(!store.isRetryingStartup)
        #expect(await storage.attempts == 2)

        await bridge.shutdown()
        await UserDefaultsPreferencesStore(suiteName: suite).resetToDefaults()
    }
}
