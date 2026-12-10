import Domain
package import SwiftUI

package struct RootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let store: AppUIStore

    package init(store: AppUIStore) {
        self.store = store
    }

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(
            systemReduceMotion: reduceMotion,
            animationsEnabled: store.preferences.animationsEnabled
        )
    }

    package var body: some View {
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
            OnboardingView(
                tokenSignIn: store.tokenSignIn,
                didCopyCommand: store.didRecentlyCopyText,
                tokenSignInError: store.unhandledActionFailure?.message,
                onSignIn: { store.send(.startDeviceSignIn) },
                onToggleAdvanced: { store.toggleTokenSignInPanel() },
                onTokenDraftChange: { store.updateTokenDraft($0) },
                onSignInWithToken: { store.send(.signInWithToken($0)) },
                onCopyText: { store.send(.copyText($0)) },
                onOpenURL: { store.send(.openExternalURL($0)) }
            )
        case .verifyingDevice(let challenge, let pollStatus):
            DeviceVerificationView(
                challenge: challenge,
                pollStatus: pollStatus,
                didCopyCode: store.didRecentlyCopyDeviceCode,
                browserOpenError: store.unhandledActionFailure?.message,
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
        FocusStageView(store: store, reduceMotion: effectiveReduceMotion)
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
            .actionOverlays(store: store, reduceMotion: effectiveReduceMotion)
            .toolbar {
                WorkspaceToolbar(store: store)
            }
            .focusable()
            .focusEffectDisabled()
            .onKeyPress { press in
                KeyboardShortcutRouter.handle(press, store: store)
            }
            .onChange(of: focusedCardIDForAnnouncement) { _, newID in
                guard newID != nil,
                    case .success(let queue, _) = store.workspaceState,
                    let card = queue.focusedCard
                else { return }
                AccessibilityAnnouncer.announce(
                    "Next task: \(card.kindLabel) in \(card.repositoryFullName), \(card.title)")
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
}
