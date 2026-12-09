import Domain
import SwiftUI

/// Main focus area: loading skeleton, partial-warning banner, focused card or Inbox Zero, queue footer, and fatal recovery.
struct FocusStageView: View {
    let store: AppUIStore
    let reduceMotion: Bool

    var body: some View {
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
                                PartialWarning(
                                    id: "fatal-fallback:\(error.title)", source: "sync",
                                    message: "\(error.title): \(error.message)")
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
                        onOpenActivityLog: { store.openActivityLogErrors() }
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
                            let ssoActionURL = metadata.partialWarnings.compactMap(\.actionURL).first
                            let bannerRetryLabel: String? =
                                inlineFailure?.1.label ?? (ssoActionURL != nil ? "Authorize SSO" : nil)
                            let bannerRetryAction: (() -> Void)? =
                                if let failure = inlineFailure {
                                    { handleRetry(failure.1) }
                                } else if let ssoActionURL {
                                    { store.send(.openExternalURL(ssoActionURL)) }
                                } else {
                                    nil
                                }
                            PartialWarningBanner(
                                title: inlineFailure?.0.title ?? "Partial results",
                                warnings: metadata.partialWarnings,
                                retryLabel: bannerRetryLabel,
                                onRetry: bannerRetryAction,
                                onDetails: { store.openActivityLogErrors() },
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
                                snoozedCount: queue.snoozedCount,
                                actionState: store.actionState(for: .inlineComposer),
                                cardActionState: store.actionState(for: .cardInlineAction),
                                inlineComposer: store.inlineComposer,
                                isSnoozePopoverPresented: Binding(
                                    get: { store.isSnoozePopoverPresented },
                                    set: { store.setSnoozePopoverPresented($0) }
                                ),
                                isScoreBreakdownPresented: Binding(
                                    get: { store.isScoreBreakdownPresented },
                                    set: { store.setScoreBreakdownPresented($0) }
                                ),
                                onOpenOnGitHub: { url in store.send(.openExternalURL(url)) },
                                onOpenComposer: { mode in
                                    store.openInlineComposer(for: card, mode: mode)
                                },
                                onComposerModeChange: { mode in
                                    store.setInlineComposerMode(mode)
                                },
                                onComposerDraftChange: { text in
                                    store.updateInlineComposerDraft(text)
                                },
                                onSubmitComposer: {
                                    guard let composer = store.inlineComposer else { return }
                                    if composer.isPR && composer.mode != .commentOnly {
                                        store.send(
                                            .submitPRReview(
                                                taskID: composer.taskID, event: composer.mode.reviewEvent,
                                                body: composer.draftText))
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
                                onMerge: {
                                    store.openMergeConfirmation(for: card)
                                },
                                onApproveWorkflows: {
                                    store.send(.approveWorkflows(taskID: card.id))
                                },
                                onMarkDone: {
                                    store.send(.markNotificationDone(taskID: card.id))
                                },
                                onDelegateToCopilot: {
                                    store.openCopilotDelegation(for: card)
                                },
                                onSnoozePreset: { preset in
                                    store.send(
                                        .snoozeFocusedTask(taskID: card.id, until: preset.targetDate(from: Date())))
                                },
                                onManageSnoozed: {
                                    store.setManageSnoozedPresented(true)
                                },
                                onSkip: { store.send(.skipFocusedTask) }
                            )
                            .id(card.id)
                            .transition(Motion.cardTransition(reduceMotion: reduceMotion))
                        } else {
                            InboxZeroView(
                                scopeTitle: queue.scopeTitle,
                                snoozedCount: queue.snoozedCount,
                                skippedCount: queue.skippedCount,
                                onCheckAgain: { store.send(.refreshWorkspace) },
                                onNewCopilotTask: {
                                    store.openCopilotDelegation(for: nil)
                                },
                                onViewSnoozed: {
                                    store.setManageSnoozedPresented(true)
                                },
                                onShowSkipped: {
                                    store.send(.unskipAllTasks)
                                }
                            )
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    .animation(
                        Motion.resolve(Motion.cardSwap, reduceMotion: reduceMotion), value: queue.focusedCard?.id)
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
}
