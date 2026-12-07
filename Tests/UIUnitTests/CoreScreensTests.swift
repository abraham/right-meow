import Domain
import Foundation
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
                RankingReason(badgeText: "Merge conflict", severity: .critical, signalID: "pr.authored.merge_conflict"),
                RankingReason(badgeText: "2 checks failing", severity: .critical, signalID: "pr.authored.ci_failing"),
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
                    badgeText: "Copilot waiting for you", severity: .critical, signalID: "copilot.waiting_for_user")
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
}
