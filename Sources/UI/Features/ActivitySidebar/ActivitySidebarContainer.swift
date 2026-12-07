import SwiftUI

/// Isolates `@Observable` tracking of `store.activityLog` so log appends do not re-evaluate `RootView`'s focus stage.
struct ActivitySidebarContainer: View {
    let store: AppUIStore

    var body: some View {
        ActivitySidebarView(
            snapshot: store.activityLog,
            expandedEntryIDs: store.expandedActivityEntryIDs,
            didCopyLog: store.didRecentlyCopyActivityLog,
            onSelectFilter: { filter in
                store.send(.selectActivityFilter(filter))
            },
            onToggleExpand: { id in
                store.toggleExpandedActivityEntry(id)
            },
            onOpenURL: { url in
                store.send(.openExternalURL(url))
            },
            onCopyLog: {
                store.send(.copyActivityLog)
            },
            onClearLog: {
                store.collapseAllActivityEntries()
                store.send(.clearActivityLog)
            },
            onClose: {
                store.send(.toggleSidebar)
            }
        )
    }
}
