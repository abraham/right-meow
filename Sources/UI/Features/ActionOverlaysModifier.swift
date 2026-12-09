import Domain
import SwiftUI

/// Bottom-of-window banners (unhandled action failures, Undo/Reopen) and the action sheets shown over the focus stage.
struct ActionOverlaysModifier: ViewModifier {
    let store: AppUIStore
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if let failure = store.unhandledActionFailure {
                        ActionFailureBanner(
                            error: failure,
                            onOpenActionURL: { url in
                                store.send(.openExternalURL(url))
                            },
                            onDismiss: {
                                store.send(.resetActionState)
                            }
                        )
                        .transition(Motion.bannerTransition(reduceMotion: reduceMotion))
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
                        .transition(Motion.bannerTransition(reduceMotion: reduceMotion))
                    }
                }
                .padding(.bottom, 48)
                .padding(.horizontal, 24)
                .animation(Motion.resolve(Motion.snap, reduceMotion: reduceMotion), value: store.undoReopenToast)
                .animation(Motion.resolve(Motion.snap, reduceMotion: reduceMotion), value: store.unhandledActionFailure)
            }
            .confirmationDialog(
                "Discard draft?",
                isPresented: Binding(
                    get: { store.isDiscardDraftConfirmationPresented },
                    set: { if !$0 { store.cancelDiscardDraft() } }
                ),
                titleVisibility: .visible
            ) {
                Button("Discard", role: .destructive) {
                    store.confirmDiscardDraft()
                }
                Button("Keep Editing", role: .cancel) {
                    store.cancelDiscardDraft()
                }
            } message: {
                Text("Your unsent text will be lost.")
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
                            store.setCloseReason(reason)
                        },
                        onConfirm: {
                            store.send(
                                .confirmCloseOrReopen(
                                    taskID: confirmation.taskID,
                                    isClosing: confirmation.isClosing,
                                    reason: confirmation.kind == .issue && confirmation.isClosing
                                        ? confirmation.issueCloseReason.issueStateReason : nil
                                )
                            )
                        },
                        onCancel: {
                            store.closeCloseReopenConfirmation()
                        },
                        onOpenActionURL: { url in
                            store.send(.openExternalURL(url))
                        }
                    )
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { store.mergeConfirmation != nil },
                    set: { if !$0 { store.closeMergeConfirmation() } }
                )
            ) {
                if let confirmation = store.mergeConfirmation {
                    MergeConfirmationSheet(
                        state: confirmation,
                        actionState: store.actionState(for: .merge),
                        onMethodChange: { method in
                            store.setMergeMethod(method)
                        },
                        onRetryOptions: {
                            store.retryMergeOptions()
                        },
                        onConfirm: {
                            if let intent = confirmation.confirmIntent {
                                store.send(intent)
                            }
                        },
                        onCancel: {
                            store.closeMergeConfirmation()
                        },
                        onOpenActionURL: { url in
                            store.send(.openExternalURL(url))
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
                            store.updateCopilotDelegation(mutate)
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
                    set: { store.setManageSnoozedPresented($0) }
                )
            ) {
                ManageSnoozedSheet(
                    items: store.snoozedItems,
                    onWakeItem: { id in
                        store.send(.unsnoozeTask(id))
                    },
                    onDismiss: {
                        store.setManageSnoozedPresented(false)
                    }
                )
            }
    }
}

extension View {
    func actionOverlays(store: AppUIStore, reduceMotion: Bool) -> some View {
        modifier(ActionOverlaysModifier(store: store, reduceMotion: reduceMotion))
    }
}
