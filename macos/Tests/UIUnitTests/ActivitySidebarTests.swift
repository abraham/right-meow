import Domain
import Foundation
import Testing
import UI

@Suite("ActivitySidebarView Tests")
struct ActivitySidebarTests {
    @Test("ActivitySidebarView constructs cleanly across empty, populated, filtered, and expanded detail states")
    @MainActor
    func activitySidebarStatesAndExpansion() {
        let store = AppUIStore { _ in }
        let entryID = UUID()
        let entry = ActivityEntrySnapshot(
            id: entryID,
            timestampText: "12:20:41",
            categoryLabel: "API 403",
            latencyText: "142ms",
            summary: "/notifications (rate limited)",
            outcome: .warning,
            redactedDetails: "Reset: 12:34 PM · token=[REDACTED]"
        )

        #expect(!store.expandedActivityEntryIDs.contains(entryID))
        store.toggleExpandedActivityEntry(entryID)
        #expect(store.expandedActivityEntryIDs.contains(entryID))
        store.toggleExpandedActivityEntry(entryID)
        #expect(!store.expandedActivityEntryIDs.contains(entryID))

        store.send(.copyActivityLog)
        #expect(store.didRecentlyCopyActivityLog)

        // Empty state
        _ = ActivitySidebarView(
            snapshot: ActivityLogSnapshot(
                isVisible: true, filter: .all, entries: [], totalEntryCount: 0, maxEntries: 500),
            onSelectFilter: { _ in },
            onToggleExpand: { _ in },
            onCopyLog: {},
            onClearLog: {},
            onClose: {}
        )

        // Populated + expanded detail state
        _ = ActivitySidebarView(
            snapshot: ActivityLogSnapshot(
                isVisible: true, filter: .errors, entries: [entry], totalEntryCount: 42, warningOrErrorCount: 1,
                maxEntries: 500),
            expandedEntryIDs: [entryID],
            didCopyLog: true,
            onSelectFilter: { _ in },
            onToggleExpand: { _ in },
            onCopyLog: {},
            onClearLog: {},
            onClose: {}
        )
    }
}
