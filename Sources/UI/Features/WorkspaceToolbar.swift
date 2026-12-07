import Domain
import SwiftUI

/// Main-window toolbar: workspace switcher, sync status, sync-warning count, refresh, Settings, and Activity Log toggle.
struct WorkspaceToolbar: ToolbarContent {
    let store: AppUIStore

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                store.toggleWorkspaceSwitcher()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                    Text(store.activeScope?.displayTitle ?? "Workspace")
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 8)
            }
            .popover(
                isPresented: Binding(
                    get: { store.isWorkspaceSwitcherPresented },
                    set: { store.setWorkspaceSwitcherPresented($0) }
                ),
                arrowEdge: .bottom
            ) {
                WorkspaceSwitcherPopover(
                    activeScope: store.activeScope,
                    workspaces: store.workspaces,
                    onSelect: { scope in
                        store.setWorkspaceSwitcherPresented(false)
                        store.send(.selectWorkspace(scope))
                    }
                )
            }
            .help("Switch workspace (⌘K)")
            .accessibilityLabel("Switch workspace")
            .accessibilityIdentifier(UIAccessibilityID.toolbarWorkspaceSwitcher)
        }

        // `.toolbar(removing: .title)` removes the default title spacer, so insert a flexible
        // spacer explicitly to keep sync status and action buttons aligned to the trailing edge.
        ToolbarSpacer(.flexible)

        ToolbarItem(placement: .primaryAction) {
            headerSyncStatus
        }
        .sharedBackgroundVisibility(.hidden)

        if headerWarningCount > 0 {
            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.openActivityLogErrors()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                        Text("\(headerWarningCount)")
                            .font(Typography.counterMono)
                    }
                }
                .help("View sync warnings in Activity Log")
                .accessibilityLabel("View \(headerWarningCount) sync warnings")
            }
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                store.send(.refreshWorkspace)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Refresh workspace tasks (⌘R)")
            .accessibilityLabel("Refresh workspace tasks")
            .accessibilityHint("Fetches latest updates from GitHub")
            .accessibilityIdentifier(UIAccessibilityID.toolbarRefresh)
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .help("Open Settings (⌘,)")
            .accessibilityLabel("Open Settings")
            .accessibilityHint("Configure account, ranking rules, snoozed tasks, and preferences")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                store.send(.toggleSidebar)
            } label: {
                Image(systemName: "sidebar.right")
            }
            .help("Toggle Activity Log (⌘L)")
            .accessibilityLabel("Toggle Activity Log sidebar")
            .accessibilityHint("Shows or hides recent API requests and user actions")
            .accessibilityIdentifier(UIAccessibilityID.toolbarActivityLog)
        }
    }

    @ViewBuilder
    private var headerSyncStatus: some View {
        switch store.workspaceState {
        case .initial, .loading:
            headerSyncStatusLabel {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Syncing...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .success(_, let metadata):
            if metadata.isRefreshing {
                headerSyncStatusLabel {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Refreshing...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if metadata.lastUpdated != nil {
                headerSyncStatusLabel {
                    Text("Synced")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .failure:
            headerSyncStatusLabel {
                Text("Sync failed")
                    .font(.caption)
                    .foregroundStyle(Theme.blocker)
            }
        }
    }

    private func headerSyncStatusLabel<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 4)
            .fixedSize()
    }

    private var headerWarningCount: Int {
        switch store.workspaceState {
        case .success(_, let metadata):
            metadata.partialWarnings.count
        case .failure(_, let previous, _) where previous != nil:
            1
        default:
            0
        }
    }
}
