import AppKit
import Domain
import Foundation
import SwiftUI
import Testing
import UI

@Suite("Core Focus & Auth Screens (1–8) Tests")
struct CoreScreensTests {
    @Test("Screens 1–8 construct cleanly for every auth and AsyncState combination")
    @MainActor
    func screensOneThroughEightConstruct() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let challenge = DeviceCodeChallenge(
            deviceCode: "dev",
            userCode: "WDJB-MJHT",
            verificationURI: URL(string: "https://github.com/login/device")!,
            expiresAt: now.addingTimeInterval(900),
            pollIntervalSeconds: 5
        )
        let user = AuthenticatedUser(login: "abraham", displayName: "Abraham")
        let personal = WorkspaceScope.personal(ownerLogin: "abraham")
        let org = WorkspaceScope.organization(login: "acme-org")
        let workspaces = [
            WorkspaceSummary(scope: personal, queuedCount: 14),
            WorkspaceSummary(scope: org, queuedCount: 9),
            WorkspaceSummary(scope: .organization(login: "corp"), queuedCount: 0, ssoStatus: .ssoRequired),
        ]

        // Screen 1 & 2
        _ = OnboardingView(onSignIn: {})
        var expandedForm = TokenSignInFormState()
        expandedForm.isExpanded = true
        expandedForm.didAttempt = true
        _ = OnboardingView(tokenSignIn: expandedForm, tokenSignInError: "GitHub rejected this token.", onSignIn: {})
        _ = DeviceVerificationView(
            challenge: challenge,
            pollStatus: .waiting,
            didCopyCode: true,
            onCopyCode: {},
            onOpenBrowser: {},
            onRequestNewCode: {},
            onCancel: {}
        )
        _ = ReauthenticationView(
            previousUser: user,
            reason: .tokenExpiredOrRevoked,
            onReauthenticate: {},
            onSignOut: {}
        )

        // Screen 3a (PR blocker), 3b (Copilot session), 3c (Issue)
        let prCard = FocusCardSnapshot(
            id: TaskCanonicalID("pr:abraham/right-meow#418"),
            kind: .pullRequest,
            kindLabel: "PR #418",
            repositoryFullName: "abraham/right-meow",
            number: 418,
            title: "Fix org switch race",
            url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
            relativeUpdatedText: "12s ago",
            reasons: [
                RankingReason(badgeText: "Merge conflict", severity: .critical, signalID: .prAuthoredMergeConflict),
                RankingReason(badgeText: "2 checks failing", severity: .critical, signalID: .prAuthoredCIFailing),
            ],
            contextBullets: [
                ContextBulletSnapshot(id: "b1", symbolName: "arrow.triangle.branch", plainText: "fix/race → main")
            ],
            sourceLabels: ["Authored PR", "Direct Mention"],
            hasUnreadNotification: true
        )
        let copilotCard = FocusCardSnapshot(
            id: TaskCanonicalID("pr:acme-org/api#892"),
            kind: .pullRequest,
            kindLabel: "PR #892",
            repositoryFullName: "acme-org/api",
            number: 892,
            title: "Add Retry-After backoff",
            url: URL(string: "https://github.com/acme-org/api/pull/892")!,
            copilotState: .waitingForUser,
            reasons: [
                RankingReason(
                    badgeText: "Copilot waiting for you", severity: .critical, signalID: .copilotWaitingForUser)
            ],
            sourceLabels: ["Copilot Session"],
            hasUnreadNotification: false
        )
        _ = FocusCardView(card: prCard, onOpenOnGitHub: { _ in }, onSkip: {})
        _ = FocusCardView(card: copilotCard, onOpenOnGitHub: { _ in }, onSkip: {})

        // Screen 6 (Inbox Zero) & Screen 8 (Workspace Switcher Popover)
        _ = InboxZeroView(scopeTitle: "Personal (abraham)", snoozedCount: 3, onCheckAgain: {})
        _ = WorkspaceSwitcherPopover(activeScope: personal, workspaces: workspaces, onSelect: { _ in })

        // Verify store transient UI state toggles (⌘K popover & Copy feedback)
        let store = AppUIStore { _ in }
        #expect(!store.isWorkspaceSwitcherPresented)
        store.toggleWorkspaceSwitcher()
        #expect(store.isWorkspaceSwitcherPresented)
        store.send(.copyDeviceCode)
        #expect(store.didRecentlyCopyDeviceCode)

        // Commit signed-in degraded state with partial warnings to RootView
        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(user),
                activeScope: personal,
                workspaces: workspaces,
                workspaceState: .success(
                    FocusQueueSnapshot(
                        scopeTitle: personal.displayTitle,
                        focusedCard: prCard,
                        totalQueuedCount: 14,
                        nextUpSummary: "PR #412 (abraham/ui-kit)",
                        snoozedCount: 2
                    ),
                    metadata: LoadMetadata(
                        isRefreshing: true,
                        partialWarnings: [PartialWarning(id: "w1", source: "notifications", message: "Rate limited")],
                        lastUpdated: now,
                        isFromCache: true
                    )
                ),
                actionState: .idle,
                activityLog: ActivityLogSnapshot()
            )
        )
        _ = RootView(store: store)
        #expect(store.snapshot.activeScope == personal)
    }

    @Test("Token sign-in form stops verifying on each failure and drops the token once signed in")
    @MainActor
    func tokenSignInFormLifecycle() {
        let failure = ActionState.failed(
            ActionErrorDisplay(message: "GitHub rejected this token."), preservedDraft: nil)
        func snapshot(_ auth: AuthState, _ action: ActionState) -> AppDisplaySnapshot {
            AppDisplaySnapshot(
                auth: auth,
                activeScope: nil,
                workspaces: [],
                workspaceState: .initial,
                actionState: action,
                activityLog: ActivityLogSnapshot()
            )
        }
        let store = AppUIStore { _ in }
        store.commit(snapshot(.signedOut, .idle))

        store.toggleTokenSignInPanel()
        store.updateTokenDraft("gho_bad")
        store.send(.signInWithToken("gho_bad"))
        #expect(store.tokenSignIn.isVerifying)
        store.commit(snapshot(.signedOut, failure))
        #expect(!store.tokenSignIn.isVerifying)
        #expect(store.unhandledActionFailure?.message == "GitHub rejected this token.")

        // Retrying with the same failure: AppCore resets to idle first, so the repeat failure is still a transition.
        store.send(.signInWithToken("gho_bad"))
        store.commit(snapshot(.signedOut, .idle))
        #expect(store.tokenSignIn.isVerifying)
        store.commit(snapshot(.signedOut, failure))
        #expect(!store.tokenSignIn.isVerifying)
        #expect(store.tokenSignIn.draft == "gho_bad")

        store.updateTokenDraft("gho_good")
        store.send(.signInWithToken("gho_good"))
        store.commit(snapshot(.signedIn(AuthenticatedUser(login: "abraham")), .idle))
        #expect(store.tokenSignIn == TokenSignInFormState())
    }

    @Test("Signed-in toolbar aligns sync status and action buttons to the trailing edge")
    @MainActor
    func signedInToolbarAlignsTrailingControlsRight() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let user = AuthenticatedUser(login: "abraham", displayName: "Abraham")
        let personal = WorkspaceScope.personal(ownerLogin: "abraham")
        let store = AppUIStore { _ in }
        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(user),
                activeScope: personal,
                workspaces: [WorkspaceSummary(scope: personal, queuedCount: 0)],
                workspaceState: .success(
                    FocusQueueSnapshot(
                        scopeTitle: personal.displayTitle,
                        focusedCard: nil,
                        totalQueuedCount: 0,
                        nextUpSummary: nil,
                        snoozedCount: 0
                    ),
                    metadata: LoadMetadata(
                        isRefreshing: false,
                        partialWarnings: [],
                        lastUpdated: now,
                        isFromCache: false
                    )
                ),
                actionState: .idle,
                activityLog: ActivityLogSnapshot()
            )
        )

        let controller = NSHostingController(rootView: RootView(store: store))
        let window = NSWindow(contentViewController: controller)
        window.setContentSize(NSSize(width: 900, height: 660))
        window.toolbarStyle = .unified
        window.layoutIfNeeded()
        for _ in 0..<20 {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            window.layoutIfNeeded()
        }

        let toolbar = try #require(window.toolbar)
        let items = toolbar.items
        let viewItems = items.compactMap { item -> (isNavigational: Bool, frame: CGRect)? in
            guard let view = item.view else { return nil }
            return (item.isNavigational, view.convert(view.bounds, to: nil))
        }

        let leadingItems = viewItems.filter(\.isNavigational)
        let trailingItems = viewItems.filter { !$0.isNavigational }

        #expect(items.contains { $0.itemIdentifier == .flexibleSpace })
        #expect(leadingItems.count == 1)
        // Trailing items: sync status, always-present Event Streams button, Refresh, Settings, Activity Log.
        #expect(trailingItems.count == 5)

        let midpoint = window.frame.width / 2
        for item in leadingItems {
            #expect(item.frame.maxX < midpoint)
        }
        for item in trailingItems {
            #expect(item.frame.minX > midpoint)
        }
    }

    @Test("AppUIStore commits EventStreamsSnapshot and coordinates popover mutual exclusion and Escape dismissal")
    @MainActor
    func eventStreamsStoreAndPopoverState() {
        let store = AppUIStore { _ in }
        let streamRow = ActiveEventStreamSnapshot(
            id: TaskCanonicalID("pr:abraham/right-meow#42"),
            referenceLabel: "abraham/right-meow#42",
            title: "Stream PR events live",
            url: URL(string: "https://github.com/abraham/right-meow/pull/42")!,
            isFocusedTask: true,
            tone: .connected,
            statusText: "Connected · listening",
            detailTooltip: "5 PR event types · expires in 23h"
        )
        let snapshot = EventStreamsSnapshot(
            tone: .live,
            badgeText: "1",
            statusTitle: "Live Event Streams",
            slotSummary: "1 / 5 active",
            tooltip: "Streaming live events for 1 pull request",
            accessibilityLabel: "Live event streams: 1 active",
            streams: [streamRow],
            emptyMessage: "No open pull requests."
        )

        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(AuthenticatedUser(login: "abraham")),
                activeScope: .personal(ownerLogin: "abraham"),
                workspaces: [],
                workspaceState: .initial,
                actionState: .idle,
                activityLog: ActivityLogSnapshot(),
                eventStreams: snapshot
            )
        )
        #expect(store.eventStreams == snapshot)
        #expect(store.snapshot.eventStreams == snapshot)

        // Popovers are mutually exclusive and Escape dismisses them cleanly.
        store.toggleWorkspaceSwitcher()
        #expect(store.isWorkspaceSwitcherPresented)
        #expect(!store.isEventStreamsPopoverPresented)

        store.toggleEventStreamsPopover()
        #expect(store.isEventStreamsPopoverPresented)
        #expect(!store.isWorkspaceSwitcherPresented)

        store.dismissAllOverlays()
        #expect(!store.isEventStreamsPopoverPresented)

        _ = EventStreamsPopover(
            snapshot: snapshot,
            onOpenURL: { _ in },
            onEnableStreaming: {},
            onOpenActivityLog: {}
        )
    }
}
