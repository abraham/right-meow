package import Domain
import SwiftUI

/// Deterministic snapshot fixtures covering every `AsyncState` and `ActionState` variant
/// for Xcode previews and unit/UI verification (zero live network or storage dependencies).
package enum SnapshotFixtures {
    package static let sampleUser = AuthenticatedUser(login: "abraham", displayName: "Abraham Williams")
    package static let personalScope = WorkspaceScope.personal(ownerLogin: "abraham")
    package static let orgScope = WorkspaceScope.organization(login: "acme-org")

    package static let sampleWorkspaces: [WorkspaceSummary] = [
        WorkspaceSummary(scope: personalScope, displayName: "Abraham Williams", queuedCount: 14),
        WorkspaceSummary(scope: orgScope, displayName: "acme-org", queuedCount: 9),
        WorkspaceSummary(
            scope: .organization(login: "corp-enterprise"), displayName: "corp-enterprise", queuedCount: 0,
            ssoStatus: .ssoRequired),
    ]

    package static let samplePRBlockerCard = FocusCardSnapshot(
        id: TaskCanonicalID("pr:abraham/right-meow#418"),
        kind: .pullRequest,
        kindLabel: "PR #418",
        repositoryFullName: "abraham/right-meow",
        number: 418,
        title: "Fix pagination race when switching organizations rapidly",
        url: URL(string: "https://github.com/abraham/right-meow/pull/418")!,
        isOpen: true,
        isDraft: false,
        relativeUpdatedText: "12s ago",
        diffSummary: "+142 / -38",
        failingChecksSummary: "swift-test (macOS 26), lint-check",
        reasons: [
            RankingReason(badgeText: "Merge conflict", severity: .critical, signalID: .prAuthoredMergeConflict),
            RankingReason(badgeText: "2 checks failing", severity: .critical, signalID: .prAuthoredCIFailing),
            RankingReason(badgeText: "Changes requested", severity: .high, signalID: .prAuthoredChangesRequested),
        ],
        urgency: .criticalPR,
        contextBullets: [
            ContextBulletSnapshot(
                id: "branch", symbolName: "arrow.triangle.branch",
                plainText: "Branch: fix/org-switch-race → main (+142 / -38)"),
            ContextBulletSnapshot(
                id: "checks", symbolName: "xmark.octagon.fill", plainText: "Failing: swift-test (macOS 26), lint-check",
                tone: .critical),
            ContextBulletSnapshot(
                id: "sources", symbolName: "tray.full",
                plainText: "Sources: Authored PR · Direct Mention · Unread Notification"),
        ],
        sourceLabels: ["Authored PR", "Direct Mention", "Unread Notification"],
        hasUnreadNotification: true,
        author: TaskPersonSnapshot(login: "abraham"),
        initiator: TaskInitiatorSnapshot(
            roleLabel: "Changes requested by",
            person: TaskPersonSnapshot(login: "octocat")
        )
    )

    package static let sampleCopilotSessionCard = FocusCardSnapshot(
        id: TaskCanonicalID("pr:acme-org/api-server#892"),
        kind: .pullRequest,
        kindLabel: "PR #892",
        repositoryFullName: "acme-org/api-server",
        number: 892,
        title: "Add rate-limit backoff headers to GraphQL client",
        url: URL(string: "https://github.com/acme-org/api-server/pull/892")!,
        isOpen: true,
        relativeUpdatedText: "6m ago",
        copilotState: .waitingForUser,
        reasons: [
            RankingReason(
                badgeText: "Copilot waiting for you", severity: .critical, signalID: .copilotWaitingForUser)
        ],
        urgency: .copilotWaiting,
        contextBullets: [
            ContextBulletSnapshot(
                id: "copilot", symbolName: "sparkles", plainText: "Copilot state: waiting_for_user (updated 6m ago)",
                tone: .critical)
        ],
        sourceLabels: ["Copilot Session"],
        hasUnreadNotification: false,
        author: TaskPersonSnapshot(login: "copilot-swe-agent[bot]")
    )

    package static let sampleIssueCard = FocusCardSnapshot(
        id: TaskCanonicalID("issue:acme-org/payments#884"),
        kind: .issue,
        kindLabel: "ISSUE #884",
        repositoryFullName: "acme-org/payments",
        number: 884,
        title: "Webhook signature verification fails on empty payload",
        url: URL(string: "https://github.com/acme-org/payments/issues/884")!,
        isOpen: true,
        relativeUpdatedText: "11m ago",
        reasons: [
            RankingReason(badgeText: "Direct mention", severity: .high, signalID: .mentionDirect),
            RankingReason(badgeText: "Assigned to you", severity: .normal, signalID: .issueAssigned),
        ],
        urgency: .high,
        sourceLabels: ["Assigned Issue", "Direct Mention"],
        hasUnreadNotification: true,
        author: TaskPersonSnapshot(login: "sara"),
        initiator: TaskInitiatorSnapshot(
            roleLabel: "Assigned by",
            person: TaskPersonSnapshot(login: "alex")
        )
    )

    package static let sampleActivityLog = ActivityLogSnapshot(
        isVisible: true,
        filter: .all,
        entries: [
            ActivityEntrySnapshot(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                timestampText: "12:20:48",
                categoryLabel: "ACTION",
                latencyText: "210ms",
                summary: "Mark read · PR #418",
                outcome: .ok,
                redactedDetails: nil
            ),
            ActivityEntrySnapshot(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                timestampText: "12:20:41",
                categoryLabel: "API 403",
                latencyText: "142ms",
                summary: "/notifications (rate limited)",
                outcome: .warning,
                redactedDetails: "Reset: 12:34 PM"
            ),
        ],
        maxEntries: 500
    )

    package static func snapshot(
        auth: AuthState = .signedIn(sampleUser),
        workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay>,
        actionState: ActionState = .idle,
        activityLog: ActivityLogSnapshot = ActivityLogSnapshot()
    ) -> AppDisplaySnapshot {
        AppDisplaySnapshot(
            auth: auth,
            activeScope: personalScope,
            workspaces: sampleWorkspaces,
            workspaceState: workspaceState,
            actionState: actionState,
            activityLog: activityLog,
            preferences: .default
        )
    }

    package static let allAsyncStateSnapshots: [String: AppDisplaySnapshot] = [
        "signedOut": snapshot(auth: .signedOut, workspaceState: .initial),
        "initial": snapshot(workspaceState: .initial),
        "loading": snapshot(
            workspaceState: .loading(
                statusMessage: "Fetching issues, PRs, notifications, reviews, and Copilot sessions...")),
        "loadedPRBlocker": snapshot(
            workspaceState: .success(
                FocusQueueSnapshot(
                    scopeTitle: personalScope.displayTitle, focusedCard: samplePRBlockerCard, totalQueuedCount: 14,
                    nextUpSummary: "PR #412 (abraham/ui-kit)", snoozedCount: 2),
                metadata: LoadMetadata(isRefreshing: false, lastUpdated: Date(timeIntervalSince1970: 1_700_000_000))
            )
        ),
        "loadedCopilotSession": snapshot(
            workspaceState: .success(
                FocusQueueSnapshot(
                    scopeTitle: orgScope.displayTitle, focusedCard: sampleCopilotSessionCard, totalQueuedCount: 9,
                    nextUpSummary: "ISSUE #884 (acme-org/payments)", snoozedCount: 0),
                metadata: LoadMetadata(isRefreshing: false)
            )
        ),
        "refreshingWithPartialWarnings": snapshot(
            workspaceState: .success(
                FocusQueueSnapshot(
                    scopeTitle: orgScope.displayTitle, focusedCard: sampleIssueCard, totalQueuedCount: 6,
                    nextUpSummary: nil, snoozedCount: 1),
                metadata: LoadMetadata(
                    isRefreshing: true,
                    partialWarnings: [
                        PartialWarning(id: "notif", source: "notifications", message: "Notifications rate-limited")
                    ],
                    isFromCache: true
                )
            ),
            activityLog: sampleActivityLog
        ),
        "emptyInboxZero": snapshot(
            workspaceState: .success(
                FocusQueueSnapshot(
                    scopeTitle: personalScope.displayTitle, focusedCard: nil, totalQueuedCount: 0, nextUpSummary: nil,
                    snoozedCount: 3),
                metadata: LoadMetadata(isRefreshing: false)
            )
        ),
        "fatalFailure": snapshot(
            workspaceState: .failure(
                UIErrorDisplay(
                    title: "Couldn't load tasks from GitHub",
                    message: "HTTP 401 Unauthorized — Your OAuth token expired."),
                previous: nil,
                retry: RetryDescriptor(label: "Re-authenticate", kind: .reauthenticate)
            )
        ),
        "actionFailedPreservingDraft": snapshot(
            workspaceState: .success(
                FocusQueueSnapshot(
                    scopeTitle: personalScope.displayTitle, focusedCard: samplePRBlockerCard, totalQueuedCount: 14,
                    nextUpSummary: nil, snoozedCount: 0),
                metadata: LoadMetadata()
            ),
            actionState: .failed(
                ActionErrorDisplay(message: "HTTP 422: Pull request is already closed"),
                preservedDraft: "Keep my review draft")
        ),
    ]
}

#if DEBUG
    // Uses PreviewProvider rather than #Preview so SwiftPM builds with CommandLineTools (which lack PreviewsMacros).
    struct RightMeowSnapshots_Previews: PreviewProvider {
        @MainActor
        static var previews: some View {
            Group {
                RootView(store: makeStore(SnapshotFixtures.allAsyncStateSnapshots["signedOut"]!))
                    .previewDisplayName("Onboarding")
                RootView(store: makeStore(SnapshotFixtures.allAsyncStateSnapshots["loading"]!))
                    .previewDisplayName("Loading Skeleton")
                RootView(store: makeStore(SnapshotFixtures.allAsyncStateSnapshots["loadedPRBlocker"]!))
                    .previewDisplayName("Loaded PR Blocker")
                RootView(store: makeStore(SnapshotFixtures.allAsyncStateSnapshots["refreshingWithPartialWarnings"]!))
                    .previewDisplayName("Refreshing + Partial Warning + Sidebar")
                RootView(store: makeStore(SnapshotFixtures.allAsyncStateSnapshots["emptyInboxZero"]!))
                    .previewDisplayName("Inbox Zero")
                RootView(store: makeStore(SnapshotFixtures.allAsyncStateSnapshots["fatalFailure"]!))
                    .previewDisplayName("Fatal Error")
                SettingsView(store: makeStore(SnapshotFixtures.allAsyncStateSnapshots["loadedPRBlocker"]!))
                    .previewDisplayName("Settings Window")
            }
        }

        @MainActor
        private static func makeStore(_ snapshot: AppDisplaySnapshot) -> AppUIStore {
            let store = AppUIStore { _ in }
            store.commit(snapshot)
            return store
        }
    }
#endif
