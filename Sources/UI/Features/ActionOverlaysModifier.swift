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
                        ActionFailureBanner(error: failure) {
                            store.send(.resetActionState)
                        }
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
                                    reason: confirmation.kind == .issue && confirmation.isClosing
                                        ? confirmation.issueCloseReason.issueStateReason : nil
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
    }
}

extension View {
    func actionOverlays(store: AppUIStore, reduceMotion: Bool) -> some View {
        modifier(ActionOverlaysModifier(store: store, reduceMotion: reduceMotion))
    }
}
