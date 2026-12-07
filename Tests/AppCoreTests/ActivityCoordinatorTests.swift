import AppCore
import Domain
import Foundation
import GitHubAPI
import Storage
import TestSupport
import Testing

private actor ActivityStateRecorder {
    private(set) var snapshots: [ActivityLogCoreState] = []
    func record(_ state: ActivityLogCoreState) {
        snapshots.append(state)
    }
    func clear() {
        snapshots.removeAll()
    }
}

@Suite("ActivityCoordinator Tests")
struct ActivityCoordinatorTests {
    @Test(
        "Lazy emission skips UI updates for .ok entries while collapsed, emits badge counts for warnings, and loads all rows when toggled open"
    )
    func lazyEmissionWhenCollapsed() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let db = try await Task.detached { try UserStateDatabase(inMemory: true, maxActivityEntries: 500) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.act.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let clipboard = RecordingSystemIO()
        let recorder = ActivityStateRecorder()

        let coordinator = ActivityCoordinator(
            activityLogStore: db,
            preferencesStore: prefs,
            clipboardCopier: clipboard,
            maxEntries: 500,
            observer: { await recorder.record($0) }
        )

        _ = await coordinator.bootstrap(isVisible: false)
        await recorder.clear()

        // Record 3 routine `.ok` API traces while collapsed -> 0 UI emissions!
        for i in 0..<3 {
            await coordinator.recordAPITrace(
                APITraceEvent(
                    timestamp: now.addingTimeInterval(TimeInterval(i)),
                    method: "GET",
                    operation: "GET /agents/tasks",
                    statusCode: 200,
                    durationMilliseconds: 120 + i
                )
            )
        }
        #expect(await recorder.snapshots.isEmpty)

        // Record a warning while collapsed -> emits lightweight state with empty entries & updated warning count!
        await coordinator.recordAPITrace(
            APITraceEvent(
                timestamp: now.addingTimeInterval(10),
                method: "GET",
                operation: "GET /notifications",
                statusCode: 403,
                durationMilliseconds: 95,
                errorSummary: "Rate limited"
            )
        )
        let afterWarning = await recorder.snapshots
        #expect(afterWarning.count == 1)
        #expect(afterWarning[0].isVisible == false)
        #expect(afterWarning[0].entries.isEmpty)
        #expect(afterWarning[0].warningOrErrorCount == 1)
        #expect(afterWarning[0].totalEntryCount == 4)

        // Toggle sidebar open -> loads all 4 persisted entries immediately!
        await coordinator.toggleSidebar()
        let opened = try #require(await recorder.snapshots.last)
        #expect(opened.isVisible == true)
        #expect(opened.entries.count == 4)
        #expect(opened.totalEntryCount == 4)
        // REST traces without a repository page (notifications) stay unlinked.
        #expect(opened.entries.allSatisfy { $0.webURL == nil })

        // Filter to Errors -> returns only the 403 warning while keeping totalEntryCount == 4!
        await coordinator.selectFilter(.errors)
        let filtered = try #require(await recorder.snapshots.last)
        #expect(filtered.filter == .errors)
        #expect(filtered.entries.count == 1)
        #expect(filtered.totalEntryCount == 4)

        await prefs.resetToDefaults()
    }

    @Test("copyRedactedLog strips secret-shaped values and clearAll resets entries and counters")
    func copyRedactedAndClear() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let db = try await Task.detached { try UserStateDatabase(inMemory: true, maxActivityEntries: 500) }.value
        let prefs = UserDefaultsPreferencesStore(suiteName: "com.abraham.right-meow.act2.\(UUID().uuidString)")
        await prefs.resetToDefaults()
        let clipboard = RecordingSystemIO()
        let recorder = ActivityStateRecorder()

        let coordinator = ActivityCoordinator(
            activityLogStore: db,
            preferencesStore: prefs,
            clipboardCopier: clipboard,
            maxEntries: 500,
            observer: { await recorder.record($0) }
        )

        _ = await coordinator.bootstrap(isVisible: true)
        let syntheticToken = "ghp" + "_1234567890abcdefghij"
        await coordinator.record(
            ActivityEntry(
                timestamp: now,
                category: .action,
                summary: "Assign to Copilot · Issue #884",
                endpointOrAction: "POST /repos/a/b/issues/884/assignees",
                durationMilliseconds: 210,
                outcome: .ok,
                redactedDetails: "base=main token=\(syntheticToken)",
                webURL: URL(string: "https://github.com/a/b/issues/884")
            )
        )
        await coordinator.recordAPITrace(
            APITraceEvent(
                timestamp: now.addingTimeInterval(1),
                method: "PUT",
                operation: "PUT /repos/a/b/pulls/418/merge",
                statusCode: 200,
                durationMilliseconds: 340
            )
        )
        let persisted = try await db.recentEntries(filter: .all, limit: 10)
        #expect(
            persisted.map(\.webURL) == [
                URL(string: "https://github.com/a/b/pull/418"), URL(string: "https://github.com/a/b/issues/884"),
            ])

        await coordinator.copyRedactedLog()
        let copiedText = try #require(await clipboard.copiedStrings.last)
        #expect(copiedText.contains("<https://github.com/a/b/issues/884>"))
        #expect(copiedText.contains("Assign to Copilot"))
        #expect(copiedText.contains("[REDACTED]"))
        #expect(!copiedText.contains(syntheticToken))

        try await coordinator.clearAll()
        let cleared = try #require(await recorder.snapshots.last)
        #expect(cleared.entries.isEmpty)
        #expect(cleared.totalEntryCount == 0)
        #expect(cleared.warningOrErrorCount == 0)

        await prefs.resetToDefaults()
    }
}
