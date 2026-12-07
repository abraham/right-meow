public import SwiftUI
import AppKit
import Domain

public struct RootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let store: AppUIStore

    public init(store: AppUIStore) {
        self.store = store
    }

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(
            systemReduceMotion: reduceMotion,
            animationsEnabled: store.preferences.animationsEnabled
        )
    }

    public var body: some View {
        Group {
            if let failure = store.startupFailure {
                StartupFailureView(
                    failure: failure,
                    isRetrying: store.isRetryingStartup,
                    onRetry: { store.send(.retryStartup) }
                )
            } else {
                authStage
            }
        }
        .environment(\.animationsEnabled, store.preferences.animationsEnabled)
        .frame(minWidth: 700, minHeight: 540)
        .toolbar(removing: .title)
    }

    @ViewBuilder
    private var authStage: some View {
        switch store.auth {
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

    private var authenticatedShell: some View {
        focusStage
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .inspector(
                isPresented: Binding(
                    get: { store.isActivitySidebarVisible },
                    set: { desired in
                        if desired != store.isActivitySidebarVisible {
                            store.send(.toggleSidebar)
                        }
                    }
                )
            ) {
                ActivitySidebarContainer(store: store)
                    .inspectorColumnWidth(
                        min: Theme.sidebarMinWidth,
                        ideal: Theme.sidebarDefaultWidth,
                        max: Theme.sidebarMaxWidth
                    )
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if let failure = store.unhandledActionFailure {
                        ActionFailureBanner(error: failure) {
                            store.send(.resetActionState)
                        }
                        .transition(Motion.bannerTransition(reduceMotion: effectiveReduceMotion))
                    }
                    if let toast = store.undoReopenToast {
                        UndoReopenToastView(
                            toast: toast,
                            onUndoReopen: {
                                store.dismissUndoReopenToast()
                                store.send(.undoCloseReopen(taskID: toast.taskID))
                            },
                            onDismiss: {
                                store.dismissUndoReopenToast()
                            }
                        )
                        .transition(Motion.bannerTransition(reduceMotion: effectiveReduceMotion))
                    }
                }
                .padding(.bottom, 48)
                .padding(.horizontal, 24)
                .animation(Motion.resolve(Motion.snap, reduceMotion: effectiveReduceMotion), value: store.undoReopenToast)
                .animation(Motion.resolve(Motion.snap, reduceMotion: effectiveReduceMotion), value: store.unhandledActionFailure)
            }
        .sheet(
            isPresented: Binding(
                get: { store.closeReopenConfirmation != nil },
                set: { if !$0 { store.closeCloseReopenConfirmation() } }
            )
        ) {
            if let confirmation = store.closeReopenConfirmation {
                CloseReopenConfirmationSheet(
                    state: confirmation,
                    actionState: store.actionState(for: .closeReopen),
                    onReasonChange: { reason in
                        store.closeReopenConfirmation?.issueCloseReason = reason
                    },
                    onConfirm: {
                        store.send(
                            .confirmCloseOrReopen(
                                taskID: confirmation.taskID,
                                isClosing: confirmation.isClosing,
                                reason: confirmation.kind == .issue && confirmation.isClosing ? confirmation.issueCloseReason : nil
                            )
                        )
                    },
                    onCancel: {
                        store.closeCloseReopenConfirmation()
                    }
                )
            }
        }
        .sheet(
            isPresented: Binding(
                get: { store.copilotDelegation != nil },
                set: { if !$0 { store.closeCopilotDelegation() } }
            )
        ) {
            if let delegation = store.copilotDelegation {
                CopilotDelegationSheet(
                    state: delegation,
                    actionState: store.actionState(for: .copilotDelegation),
                    onUpdate: { mutate in
                        guard var updated = store.copilotDelegation else { return }
                        mutate(&updated)
                        store.copilotDelegation = updated
                    },
                    onSelectRepository: { repo in
                        store.selectCopilotRepository(repo)
                    },
                    onRetryAvailability: {
                        store.retryCopilotCapabilityCheck()
                    },
                    onSubmit: {
                        guard let current = store.copilotDelegation else { return }
                        store.send(.submitCopilotDelegation(current.makeSubmission()))
                    },
                    onOpenSettingsURL: { url in
                        store.send(.openExternalURL(url))
                    },
                    onDismiss: {
                        store.closeCopilotDelegation()
                    }
                )
            }
        }
        .sheet(
            isPresented: Binding(
                get: { store.isManageSnoozedPresented },
                set: { store.isManageSnoozedPresented = $0 }
            )
        ) {
            ManageSnoozedSheet(
                items: store.snoozedItems,
                onWakeItem: { id in
                    store.send(.unsnoozeTask(id))
                },
                onDismiss: {
                    store.isManageSnoozedPresented = false
                }
            )
        }
        .toolbar {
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
                        set: { store.isWorkspaceSwitcherPresented = $0 }
                    ),
                    arrowEdge: .bottom
                ) {
                    WorkspaceSwitcherPopover(
                        activeScope: store.activeScope,
                        workspaces: store.workspaces,
                        onSelect: { scope in
                            store.isWorkspaceSwitcherPresented = false
                            store.send(.selectWorkspace(scope))
                        }
                    )
                }
                .help("Switch workspace (⌘K)")
                .accessibilityLabel("Switch workspace")
                .accessibilityIdentifier(UIAccessibilityID.toolbarWorkspaceSwitcher)
            }

            ToolbarItem(placement: .primaryAction) {
                headerSyncStatus
            }
            .sharedBackgroundVisibility(.hidden)

            if headerWarningCount > 0 {
                ToolbarSpacer(.fixed, placement: .primaryAction)

                ToolbarItem(placement: .primaryAction) {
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
        .focusable()
        .focusEffectDisabled()
        .onKeyPress { press in
            handleKeyPress(press)
        }
        .onChange(of: focusedCardIDForAnnouncement) { _, newID in
            guard newID != nil,
                  case .success(let queue, _) = store.workspaceState,
                  let card = queue.focusedCard
            else { return }
            AccessibilityAnnouncer.announce("Next task: \(card.kindLabel) in \(card.repositoryFullName), \(card.title)")
        }
        .onChange(of: store.actionState) { _, newState in
            if case .failed(let error, _) = newState {
                AccessibilityAnnouncer.announce("Action failed: \(error.message)")
            } else if case .succeeded(let feedback) = newState {
                AccessibilityAnnouncer.announce(feedback.message)
            }
        }
    }

    private var focusedCardIDForAnnouncement: TaskCanonicalID? {
        if case .success(let queue, _) = store.workspaceState {
            return queue.focusedCard?.id
        }
        return nil
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        let mappedKey: TriageShortcutKey
        if press.key == .rightArrow {
            mappedKey = .rightArrow
        } else if press.key == .escape {
            mappedKey = .escape
        } else if !press.characters.isEmpty {
            mappedKey = .character(press.characters)
        } else {
            return .ignored
        }

        let isEditingText = (NSApp?.keyWindow?.firstResponder is NSTextView)
        let hasOverlay = store.inlineComposer != nil
            || store.closeReopenConfirmation != nil
            || store.copilotDelegation != nil
            || store.isWorkspaceSwitcherPresented
            || store.isSnoozePopoverPresented
            || store.isManageSnoozedPresented

        let focusedCard: FocusCardSnapshot?
        if case .success(let queue, _) = store.workspaceState {
            focusedCard = queue.focusedCard
        } else {
            focusedCard = nil
        }

        let context = ShortcutRoutingContext(
            isEditingText: isEditingText,
            hasOpenOverlayOrComposer: hasOverlay,
            focusedCard: focusedCard
        )
        let hasModifier = press.modifiers.contains(.command) || press.modifiers.contains(.control)
        guard let command = KeyboardShortcutRouter.resolve(
            key: mappedKey,
            hasCommandOrControl: hasModifier,
            context: context
        ) else {
            return .ignored
        }

        switch command {
        case .openOnGitHub(let url):
            store.send(.openExternalURL(url))
        case .openComposer(let mode):
            if let card = focusedCard {
                store.openInlineComposer(for: card, mode: mode)
            }
        case .markNotificationRead(let taskID):
            store.send(.markNotificationRead(taskID: taskID))
        case .openCopilotDelegation:
            store.openCopilotDelegation(for: focusedCard)
        case .toggleSnoozePopover:
            store.isSnoozePopoverPresented.toggle()
        case .skipFocusedTask:
            store.send(.skipFocusedTask)
        case .dismissOverlay:
            store.closeInlineComposer()
            store.closeCloseReopenConfirmation()
            store.closeCopilotDelegation()
            store.isWorkspaceSwitcherPresented = false
            store.isSnoozePopoverPresented = false
            store.isManageSnoozedPresented = false
        }
        return .handled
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

    private var focusStage: some View {
        AsyncContentView(
            state: store.workspaceState,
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
        VStack(spacing: 0) {
            GeometryReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 16) {
                        let warningSignature = metadata.partialWarnings.map(\.id).joined(separator: "|")
                        if !metadata.partialWarnings.isEmpty && store.dismissedWarningSignature != warningSignature {
                            PartialWarningBanner(
                                title: inlineFailure?.0.title ?? "Partial results",
                                warnings: metadata.partialWarnings,
                                retryLabel: inlineFailure?.1.label,
                                onRetry: inlineFailure.map { failure in { handleRetry(failure.1) } },
                                onDetails: openActivityLogErrors,
                                onDismiss: {
                                    withAnimation(Motion.resolve(Motion.snap, reduceMotion: effectiveReduceMotion)) {
                                        store.dismissWarnings(signature: warningSignature)
                                    }
                                }
                            )
                            .transition(Motion.bannerTransition(reduceMotion: effectiveReduceMotion))
                        }

                        if let card = queue.focusedCard {
                            FocusCardView(
                                card: card,
                                snoozedCount: queue.snoozedCount,
                                actionState: store.actionState(for: .inlineComposer),
                                inlineComposer: store.inlineComposer,
                                isSnoozePopoverPresented: Binding(
                                    get: { store.isSnoozePopoverPresented },
                                    set: { store.isSnoozePopoverPresented = $0 }
                                ),
                                onOpenOnGitHub: { url in store.send(.openExternalURL(url)) },
                                onOpenComposer: { mode in
                                    store.openInlineComposer(for: card, mode: mode)
                                },
                                onComposerModeChange: { mode in
                                    store.inlineComposer?.mode = mode
                                },
                                onComposerDraftChange: { text in
                                    store.inlineComposer?.draftText = text
                                },
                                onSubmitComposer: {
                                    guard let composer = store.inlineComposer else { return }
                                    if composer.isPR && composer.mode != .commentOnly {
                                        store.send(.submitPRReview(taskID: composer.taskID, mode: composer.mode, body: composer.draftText))
                                    } else {
                                        store.send(.submitComment(taskID: composer.taskID, body: composer.draftText))
                                    }
                                },
                                onCloseComposer: {
                                    store.closeInlineComposer()
                                },
                                onCloseOrReopen: {
                                    store.openCloseReopenConfirmation(for: card)
                                },
                                onMarkRead: {
                                    store.send(.markNotificationRead(taskID: card.id))
                                },
                                onDelegateToCopilot: {
                                    store.openCopilotDelegation(for: card)
                                },
                                onSnoozePreset: { preset in
                                    store.send(.snoozeFocusedTask(taskID: card.id, until: preset.targetDate(from: Date())))
                                },
                                onManageSnoozed: {
                                    store.isManageSnoozedPresented = true
                                },
                                onSkip: { store.send(.skipFocusedTask) }
                            )
                            .id(card.id)
                            .transition(Motion.cardTransition(reduceMotion: effectiveReduceMotion))
                        } else {
                            InboxZeroView(
                                scopeTitle: queue.scopeTitle,
                                snoozedCount: queue.snoozedCount,
                                onCheckAgain: { store.send(.refreshWorkspace) },
                                onNewCopilotTask: {
                                    store.openCopilotDelegation(for: nil)
                                },
                                onViewSnoozed: {
                                    store.isManageSnoozedPresented = true
                                }
                            )
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    .animation(Motion.resolve(Motion.cardSwap, reduceMotion: effectiveReduceMotion), value: queue.focusedCard?.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if queue.focusedCard != nil {
                queueFooter(queue: queue, isDegraded: !metadata.partialWarnings.isEmpty || inlineFailure != nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func queueFooter(queue: FocusQueueSnapshot, isDegraded: Bool) -> some View {
        HStack(spacing: 8) {
            Text("1 of \(queue.totalQueuedCount) queued in \(queue.scopeTitle)")
                .font(Typography.counterMono)
                .foregroundStyle(.secondary)
                .lineLimit(1)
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
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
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
        if !store.isActivitySidebarVisible {
            store.send(.toggleSidebar)
        }
    }
}

/// Isolates `@Observable` tracking of `store.activityLog` so log appends do not re-evaluate `RootView`'s focus stage.
private struct ActivitySidebarContainer: View {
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
            onCopyLog: {
                store.send(.copyActivityLog)
            },
            onClearLog: {
                store.expandedActivityEntryIDs.removeAll()
                store.send(.clearActivityLog)
            },
            onClose: {
                store.send(.toggleSidebar)
            }
        )
    }
}
