public import SwiftUI
import Domain

public struct RootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let store: AppUIStore

    public init(store: AppUIStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            switch store.snapshot.auth {
            case .unknown:
                ProgressView("Starting Right Meow...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                OnboardingView {
                    store.send(.startDeviceSignIn)
                }
            case .verifyingDevice(let challenge, let pollStatus):
                DeviceVerificationView(
                    challenge: challenge,
                    pollStatus: pollStatus,
                    didCopyCode: store.didRecentlyCopyDeviceCode,
                    onCopyCode: { store.send(.copyDeviceCode) },
                    onOpenBrowser: { store.send(.openDeviceVerificationPage) },
                    onRequestNewCode: { store.send(.startDeviceSignIn) },
                    onCancel: { store.send(.cancelSignIn) }
                )
            case .reauthenticationRequired(let previousUser, let reason):
                ReauthenticationView(
                    previousUser: previousUser,
                    reason: reason,
                    onReauthenticate: { store.send(.startDeviceSignIn) },
                    onSignOut: { store.send(.signOut) }
                )
            case .signedIn:
                authenticatedShell
            }
        }
        .frame(minWidth: 700, minHeight: 540)
    }

    private var authenticatedShell: some View {
        HStack(spacing: 0) {
            focusStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if store.snapshot.activityLog.isVisible {
                Divider()
                activitySidebar
                    .frame(width: Theme.sidebarDefaultWidth)
                    .transition(Motion.drawerTransition(edge: .trailing, reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.resolve(Motion.drawer, reduceMotion: reduceMotion), value: store.snapshot.activityLog.isVisible)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.toggleWorkspaceSwitcher()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                        Text(store.snapshot.activeScope?.displayTitle ?? "Workspace")
                            .font(.callout.weight(.medium))
                    }
                }
                .popover(
                    isPresented: Binding(
                        get: { store.isWorkspaceSwitcherPresented },
                        set: { store.isWorkspaceSwitcherPresented = $0 }
                    ),
                    arrowEdge: .bottom
                ) {
                    WorkspaceSwitcherPopover(
                        activeScope: store.snapshot.activeScope,
                        workspaces: store.snapshot.workspaces,
                        onSelect: { scope in
                            store.isWorkspaceSwitcherPresented = false
                            store.send(.selectWorkspace(scope))
                        }
                    )
                }
                .accessibilityLabel("Switch workspace")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                headerSyncStatus

                if headerWarningCount > 0 {
                    Button {
                        openActivityLogErrors()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.warning)
                            Text("\(headerWarningCount)")
                                .font(Typography.counterMono)
                        }
                    }
                    .accessibilityLabel("View \(headerWarningCount) sync warnings")
                }

                Button {
                    store.send(.refreshWorkspace)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh workspace tasks")

                Button {
                    store.send(.toggleSidebar)
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .accessibilityLabel("Toggle Activity Log sidebar")
            }
        }
    }

    @ViewBuilder
    private var headerSyncStatus: some View {
        switch store.snapshot.workspaceState {
        case .initial, .loading:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Syncing...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .success(_, let metadata):
            if metadata.isRefreshing {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Refreshing...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if metadata.lastUpdated != nil {
                Text("Synced")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failure:
            Text("Sync failed")
                .font(.caption)
                .foregroundStyle(Theme.blocker)
        }
    }

    private var headerWarningCount: Int {
        switch store.snapshot.workspaceState {
        case .success(_, let metadata):
            metadata.partialWarnings.count
        case .failure(_, let previous, _) where previous != nil:
            1
        default:
            0
        }
    }

    private var focusStage: some View {
        AsyncContentView(
            state: store.snapshot.workspaceState,
            initial: {
                FocusCardSkeletonView(statusMessage: "Preparing workspace...")
            },
            loading: { message in
                FocusCardSkeletonView(statusMessage: message ?? "Syncing sources...")
            },
            success: { queue, metadata in
                loadedFocusStage(queue: queue, metadata: metadata, inlineFailure: nil)
            },
            failure: { error, previous, retry in
                if let cachedQueue = previous {
                    loadedFocusStage(
                        queue: cachedQueue,
                        metadata: LoadMetadata(
                            isRefreshing: false,
                            partialWarnings: [
                                PartialWarning(id: "fatal-fallback:\(error.title)", source: "sync", message: "\(error.title): \(error.message)"),
                            ],
                            isFromCache: true
                        ),
                        inlineFailure: (error, retry)
                    )
                } else {
                    ErrorRecoveryView(
                        error: error,
                        retry: retry,
                        onRetry: { handleRetry(retry) },
                        onOpenActivityLog: openActivityLogErrors
                    )
                }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadedFocusStage(
        queue: FocusQueueSnapshot,
        metadata: LoadMetadata,
        inlineFailure: (UIErrorDisplay, RetryDescriptor)?
    ) -> some View {
        VStack(spacing: 16) {
            let warningSignature = metadata.partialWarnings.map(\.id).joined(separator: "|")
            if !metadata.partialWarnings.isEmpty && store.dismissedWarningSignature != warningSignature {
                PartialWarningBanner(
                    warnings: metadata.partialWarnings,
                    onDetails: openActivityLogErrors,
                    onDismiss: {
                        withAnimation(Motion.resolve(Motion.snap, reduceMotion: reduceMotion)) {
                            store.dismissWarnings(signature: warningSignature)
                        }
                    }
                )
                .transition(Motion.bannerTransition(reduceMotion: reduceMotion))
            }

            if let card = queue.focusedCard {
                FocusCardView(
                    card: card,
                    onOpenOnGitHub: { url in store.send(.openExternalURL(url)) },
                    onSkip: { store.send(.skipFocusedTask) }
                )
                .id(card.id)
                .transition(Motion.cardTransition(reduceMotion: reduceMotion))

                queueFooter(queue: queue, isDegraded: !metadata.partialWarnings.isEmpty || inlineFailure != nil)
            } else {
                InboxZeroView(
                    scopeTitle: queue.scopeTitle,
                    snoozedCount: queue.snoozedCount,
                    onCheckAgain: { store.send(.refreshWorkspace) }
                )
            }
        }
        .padding(28)
        .animation(Motion.resolve(Motion.cardSwap, reduceMotion: reduceMotion), value: queue.focusedCard?.id)
    }

    private func queueFooter(queue: FocusQueueSnapshot, isDegraded: Bool) -> some View {
        HStack(spacing: 8) {
            Text("1 of \(queue.totalQueuedCount) queued in \(queue.scopeTitle)")
                .font(Typography.counterMono)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())

            if let nextUp = queue.nextUpSummary {
                Text("· Next up: \(nextUp)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else if isDegraded {
                Text("· showing cached + partial live results")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: Theme.cardMaxWidth, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private func handleRetry(_ retry: RetryDescriptor) {
        switch retry.kind {
        case .refresh:
            store.send(.refreshWorkspace)
        case .reauthenticate:
            store.send(.startDeviceSignIn)
        case .openSSO(let url):
            store.send(.openExternalURL(url))
        }
    }

    private func openActivityLogErrors() {
        store.send(.selectActivityFilter(.errors))
        if !store.snapshot.activityLog.isVisible {
            store.send(.toggleSidebar)
        }
    }

    private var activitySidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Activity Log")
                    .font(.headline)
                Spacer()
                Button("Clear") {
                    store.send(.clearActivityLog)
                }
                .buttonStyle(.borderless)
            }
            .padding([.top, .horizontal], 12)

            if store.snapshot.activityLog.entries.isEmpty {
                Spacer()
                Text("No activity recorded yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List(store.snapshot.activityLog.entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(entry.timestampText) · \(entry.categoryLabel)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(entry.summary)
                            .font(.callout)
                    }
                }
                .listStyle(.plain)
            }
        }
        .background(.regularMaterial)
    }
}
