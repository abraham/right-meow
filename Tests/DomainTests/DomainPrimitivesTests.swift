import Domain
import Foundation
import Testing

@Suite("Domain primitives (WorkspaceScope, ActionState, main-thread guard)")
struct DomainPrimitivesTests {
    @Test("WorkspaceScope matches repository owners case-insensitively")
    func workspaceScopeMatching() {
        let personal = WorkspaceScope.personal(ownerLogin: "Abraham")
        #expect(personal.matches(repoOwner: "abraham"))
        #expect(personal.matches(repoOwner: "ABRAHAM"))
        #expect(!personal.matches(repoOwner: "acme-org"))

        let org = WorkspaceScope.organization(login: "acme-org")
        #expect(org.matches(repoOwner: "ACME-ORG"))
        #expect(!org.matches(repoOwner: "abraham"))
    }

    @Test("ActionState pins focus whenever non-idle")
    func actionStateFocusPin() {
        #expect(!ActionState.idle.isFocusPinned)
        #expect(ActionState.submitting(label: "Approving...").isFocusPinned)
        #expect(
            ActionState.failed(
                ActionErrorDisplay(message: "HTTP 422"),
                preservedDraft: "Keep my review text"
            ).isFocusPinned
        )
    }

    private static func verifyOffMainSynchronously() -> Bool {
        assertNotMainThread()
        return !Thread.isMainThread
    }

    @Test("assertNotMainThread passes on background task")
    func offMainGuardPassesOffMain() async {
        let ranOffMain = await Task.detached {
            Self.verifyOffMainSynchronously()
        }.value
        #expect(ranOffMain)
    }

    @Test("AppPreferences decodes legacy payloads missing liveEventStreamingEnabled and clamps refresh interval")
    func appPreferencesLegacyDecoding() throws {
        let original = AppPreferences(
            rankingPolicy: .balanced,
            autoRefreshSeconds: 120,
            sidebarVisible: true,
            animationsEnabled: false,
            liveEventStreamingEnabled: false
        )
        let encoded = try JSONEncoder().encode(original)
        var rawObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        rawObject.removeValue(forKey: "liveEventStreamingEnabled")
        rawObject["autoRefreshSeconds"] = 10
        let legacyData = try JSONSerialization.data(withJSONObject: rawObject)

        let decoded = try JSONDecoder().decode(AppPreferences.self, from: legacyData)
        #expect(decoded.rankingPolicy == .balanced)
        #expect(decoded.autoRefreshSeconds == 30)
        #expect(decoded.sidebarVisible)
        #expect(!decoded.animationsEnabled)
        #expect(decoded.liveEventStreamingEnabled)
    }

    @Test("EventStreamOverallStatus resolves availability, pause, connecting, degraded, and live states")
    func eventStreamOverallStatusResolution() {
        let prURL = URL(string: "https://github.com/acme/app/pull/1")!
        let connected = ActiveEventStream(
            id: TaskCanonicalID("pr:acme/app#1"),
            repositoryFullName: "acme/app",
            prNumber: 1,
            title: "Fix crash",
            url: prURL,
            connectionState: .connected,
            isFocusedTask: true
        )
        let connecting = ActiveEventStream(
            id: TaskCanonicalID("pr:acme/app#2"),
            repositoryFullName: "acme/app",
            prNumber: 2,
            title: "Add tests",
            url: URL(string: "https://github.com/acme/app/pull/2")!,
            connectionState: .connecting
        )
        let reconnecting = ActiveEventStream(
            id: TaskCanonicalID("pr:acme/app#3"),
            repositoryFullName: "acme/app",
            prNumber: 3,
            title: "Refactor",
            url: URL(string: "https://github.com/acme/app/pull/3")!,
            connectionState: .reconnecting(attempt: 2, nextRetryAt: nil)
        )

        #expect(
            EventStreamOverallStatus.resolve(
                availability: .previewNotEnabled, pauseReason: nil, limitReached: false, streams: []
            ) == .unavailable(.previewNotEnabled)
        )
        #expect(
            EventStreamOverallStatus.resolve(
                availability: .disabled, pauseReason: nil, limitReached: false, streams: [connected]
            ) == .paused(.disabledByUser)
        )
        #expect(
            EventStreamOverallStatus.resolve(
                availability: .available, pauseReason: .offline, limitReached: false, streams: [connected]
            ) == .paused(.offline)
        )
        #expect(
            EventStreamOverallStatus.resolve(
                availability: .available, pauseReason: nil, limitReached: false, streams: []
            ) == .idle
        )
        #expect(
            EventStreamOverallStatus.resolve(
                availability: .available, pauseReason: nil, limitReached: false, streams: [connected]
            ) == .live(connectedCount: 1)
        )
        #expect(
            EventStreamOverallStatus.resolve(
                availability: .available, pauseReason: nil, limitReached: false, streams: [connected, connecting]
            ) == .connecting(connectedCount: 1, totalCount: 2)
        )
        #expect(
            EventStreamOverallStatus.resolve(
                availability: .available, pauseReason: nil, limitReached: false, streams: [connected, reconnecting]
            ) == .degraded(connectedCount: 1, totalCount: 2)
        )
        #expect(
            EventStreamOverallStatus.resolve(
                availability: .available, pauseReason: nil, limitReached: true, streams: [connected]
            ) == .degraded(connectedCount: 1, totalCount: 1)
        )
    }
}
