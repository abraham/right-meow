import Domain
import Foundation
import Storage
import TestSupport
import Testing

@Suite("System I/O & preferences")
struct SystemIOAndPreferencesTests {
    @Test("SystemURLOpener rejects non-https URL schemes")
    func urlOpenerRejectsNonHTTPS() async {
        let opener = SystemURLOpener()
        let fileURL = URL(string: "file:///etc/passwd")!
        let httpURL = URL(string: "http://example.com")!

        await #expect(throws: SystemIOError.disallowedURLScheme("file")) {
            try await opener.openExternalURL(fileURL)
        }
        await #expect(throws: SystemIOError.disallowedURLScheme("http")) {
            try await opener.openExternalURL(httpURL)
        }
    }

    @Test("UserDefaultsPreferencesStore persists and clamps values in an isolated suite")
    func preferencesStoreIsolatedSuite() async {
        let suite = "com.abraham.right-meow.tests.\(UUID().uuidString)"
        let store = UserDefaultsPreferencesStore(suiteName: suite)
        await store.resetToDefaults()

        let updated = await store.update { prefs in
            prefs.autoRefreshSeconds = 5  // should clamp to 30
            prefs.sidebarVisible = true
            prefs.lastWorkspaceScope = .organization(login: "acme-org")
        }
        #expect(updated.autoRefreshSeconds == 30)
        #expect(updated.sidebarVisible)
        #expect(updated.lastWorkspaceScope == .organization(login: "acme-org"))

        let reloaded = await store.load()
        #expect(reloaded == updated)
        await store.resetToDefaults()
    }

    @Test("InMemoryActivityLogStore enforces max entry cap")
    func activityLogBoundedCap() async throws {
        let store = InMemoryActivityLogStore(maxEntries: 5)
        for idx in 0..<10 {
            await store.append(
                ActivityEntry(
                    category: .api,
                    summary: "Request \(idx)",
                    endpointOrAction: "GET /test",
                    outcome: .ok
                )
            )
        }
        let entries = try await store.recentEntries(filter: .all, limit: 20)
        #expect(entries.count == 5)
        #expect(entries.first?.summary == "Request 9")
    }
}
