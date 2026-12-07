import Domain
import Foundation
import Testing
import UI

@Suite("In-App Action UI Flows (Screens 9–12) Tests")
struct ActionFlowsUITests {
    private func makeCard(kind: TaskKind = .pullRequest, number: Int = 418, isOpen: Bool = true) -> FocusCardSnapshot {
        FocusCardSnapshot(
            id: TaskCanonicalID("\(kind == .pullRequest ? "pr" : "issue"):acme-org/payments#\(number)"),
            kind: kind,
            kindLabel: "\(kind == .pullRequest ? "PR" : "ISSUE") #\(number)",
            repositoryFullName: "acme-org/payments",
            number: number,
            title: "Webhook signature verification fails on empty payload",
            url: URL(string: "https://github.com/acme-org/payments/issues/\(number)")!,
            isOpen: isOpen,
            reasons: [],
            sourceLabels: ["Assigned Issue"],
            hasUnreadNotification: true
        )
    }

    @Test("Inline composer enforces body validation and preserves draft text when ActionState transitions to .failed")
    @MainActor
    func inlineComposerDraftPreservation() {
        let store = AppUIStore { _ in }
        let prCard = makeCard(kind: .pullRequest, number: 418)

        store.openInlineComposer(for: prCard, mode: .requestChanges)
        #expect(store.inlineComposer?.canSubmit == false)

        // Approve permits empty body; Request Changes requires text.
        store.setInlineComposerMode(.approve)
        #expect(store.inlineComposer?.canSubmit == true)
        store.setInlineComposerMode(.requestChanges)
        store.updateInlineComposerDraft("Please cancel the prior Task before swap.")
        #expect(store.inlineComposer?.canSubmit == true)

        // Commit .failed ActionState -> draft must remain completely untouched!
        let failedSnapshot = AppDisplaySnapshot(
            auth: .signedIn(AuthenticatedUser(login: "abraham")),
            activeScope: .organization(login: "acme-org"),
            workspaces: [],
            workspaceState: .initial,
            actionState: .failed(
                ActionErrorDisplay(message: "HTTP 422: Pull request is already closed"),
                preservedDraft: "Please cancel the prior Task before swap."
            ),
            activityLog: ActivityLogSnapshot()
        )
        store.commit(failedSnapshot)
        #expect(store.inlineComposer?.draftText == "Please cancel the prior Task before swap.")

        // Commit .succeeded -> composer dismisses cleanly.
        let succeededSnapshot = AppDisplaySnapshot(
            auth: .signedIn(AuthenticatedUser(login: "abraham")),
            activeScope: .organization(login: "acme-org"),
            workspaces: [],
            workspaceState: .initial,
            actionState: .succeeded(SuccessFeedback(message: "Review submitted")),
            activityLog: ActivityLogSnapshot()
        )
        store.commit(succeededSnapshot)
        #expect(store.inlineComposer == nil)
    }

    @Test("CopilotDelegationSheetState enforces confirmation + prompt rules and omits blank optional fields")
    func copilotDelegationValidationAndSubmission() {
        var issueState = CopilotDelegationSheetState(
            taskID: TaskCanonicalID("issue:acme-org/payments#884"),
            issueNumber: 884,
            mode: .assignIssue(issueNumber: 884),
            targetRepository: "acme-org/payments",
            baseBranch: "main",
            selectedModel: "",
            customAgent: "   ",
            instructionsOrPrompt: "Add 0-byte test",
            isConfirmed: false,
            availability: .available
        )
        #expect(issueState.canSubmit == false)
        issueState.isConfirmed = true
        #expect(issueState.canSubmit == true)

        let submission = issueState.makeSubmission()
        #expect(submission.model == nil)
        #expect(submission.customAgent == nil)
        #expect(submission.baseBranch == "main")

        // Standalone task requires non-empty prompt even when confirmed.
        var standalone = CopilotDelegationSheetState(
            mode: .standaloneTask,
            targetRepository: "acme-org/payments",
            instructionsOrPrompt: "   ",
            isConfirmed: true,
            availability: .available
        )
        #expect(standalone.canSubmit == false)
        standalone.instructionsOrPrompt = "Fix flaky webhook test"
        #expect(standalone.canSubmit == true)
    }

    @Test("SnoozePreset computes deterministic future target dates")
    func snoozePresetTargetDates() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        // Sunday 2026-12-06 12:00:00 UTC
        let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 0))!

        #expect(SnoozePreset.oneHour.targetDate(from: now, calendar: utc) == now.addingTimeInterval(3_600))
        #expect(
            SnoozePreset.laterToday.targetDate(from: now, calendar: utc)
                == utc.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 16, minute: 0)))
        #expect(
            SnoozePreset.tomorrowMorning.targetDate(from: now, calendar: utc)
                == utc.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0)))
        #expect(
            SnoozePreset.nextWeek.targetDate(from: now, calendar: utc)
                == utc.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0)))
    }

    @Test("Screens 9–12 views construct cleanly across available, unavailable, submitting, and failed states")
    @MainActor
    func screensNineThroughTwelveConstruct() {
        let issueCard = makeCard(kind: .issue, number: 884)
        let composer = InlineComposerState(
            taskID: issueCard.id, headerTitle: "COMMENT · ISSUE #884", isPR: false, mode: .commentOnly,
            draftText: "Draft")
        _ = InlineComposerView(
            state: composer,
            actionState: .failed(ActionErrorDisplay(message: "HTTP 422"), preservedDraft: "Draft"),
            onModeChange: { _ in },
            onDraftChange: { _ in },
            onSubmit: {},
            onCancel: {}
        )

        let confirm = CloseReopenConfirmationState(
            taskID: issueCard.id,
            kind: .issue,
            number: 884,
            title: issueCard.title,
            repositoryFullName: issueCard.repositoryFullName,
            isClosing: true
        )
        #expect(confirm.heading == "Close Issue #884?")
        _ = CloseReopenConfirmationSheet(
            state: confirm, actionState: .submitting(label: "Closing..."), onReasonChange: { _ in }, onConfirm: {},
            onCancel: {})
        _ = UndoReopenToastView(
            toast: UndoReopenToastState(taskID: issueCard.id, message: "Closed #884"), onUndoReopen: {}, onDismiss: {})

        let unavailableCopilot = CopilotDelegationSheetState(
            targetRepository: "acme-org/payments",
            availability: .unavailable(
                repoFullName: "acme-org/payments",
                settingsURL: URL(string: "https://github.com/acme-org/payments/settings")!)
        )
        _ = CopilotDelegationSheet(
            state: unavailableCopilot, actionState: .idle, onUpdate: { _ in }, onSubmit: {},
            onOpenSettingsURL: { _ in }, onDismiss: {})

        _ = SnoozePopoverView(snoozedCount: 3, onSelectPreset: { _ in }, onSkipSession: {}, onManageSnoozed: {})
        _ = ManageSnoozedSheet(
            items: [
                SnoozedItemDisplay(
                    id: issueCard.id, title: issueCard.title, scopeTitle: "acme-org", remainingText: "52m")
            ],
            onWakeItem: { _ in },
            onDismiss: {}
        )
    }

    @Test("AppUIStore dispatches prepareCopilotDelegation and applies available/unavailable capabilities")
    @MainActor
    func copilotCapabilityResolutionInStore() {
        final class IntentBox: @unchecked Sendable {
            var intents: [UIIntent] = []
        }
        let box = IntentBox()
        let store = AppUIStore { intent in
            box.intents.append(intent)
        }
        let issueCard = makeCard(kind: .issue, number: 884)

        store.openCopilotDelegation(for: issueCard)
        #expect(store.copilotDelegation?.availability == .checking)
        #expect(box.intents == [.prepareCopilotDelegation(owner: "acme-org", repo: "payments")])

        // Stale response for another repository is ignored.
        store.applyCopilotCapability(
            RepoCapability(
                repoFullName: "other-org/other-repo", copilotAvailable: false, defaultBranch: "trunk", customAgents: [])
        )
        #expect(store.copilotDelegation?.availability == .checking)

        // Matching available response updates default branch and custom agents.
        store.applyCopilotCapability(
            RepoCapability(
                repoFullName: "acme-org/payments",
                copilotAvailable: true,
                defaultBranch: "develop",
                customAgents: ["test-writer"]
            )
        )
        #expect(store.copilotDelegation?.availability == .available)
        #expect(store.copilotDelegation?.baseBranch == "develop")
        #expect(store.copilotDelegation?.availableCustomAgents == ["test-writer"])

        // Matching unavailable response transitions cleanly to fallback state.
        store.applyCopilotCapability(
            RepoCapability(
                repoFullName: "acme-org/payments", copilotAvailable: false, defaultBranch: "main", customAgents: [])
        )
        if case .unavailable(let repo, let settingsURL) = store.copilotDelegation?.availability {
            #expect(repo == "acme-org/payments")
            #expect(settingsURL.absoluteString.contains("acme-org/payments/settings"))
        } else {
            Issue.record("Expected .unavailable fallback state")
        }
    }

    @Test("Close/Reopen confirmation stays open through submitting/failed and shows Undo toast only on .succeeded")
    @MainActor
    func closeReopenConfirmationLifecycle() {
        final class IntentBox: @unchecked Sendable {
            var intents: [UIIntent] = []
        }
        let box = IntentBox()
        let store = AppUIStore { box.intents.append($0) }
        let issueCard = makeCard(kind: .issue, number: 884, isOpen: true)

        store.openCloseReopenConfirmation(for: issueCard)
        #expect(store.closeReopenConfirmation != nil)
        #expect(store.undoReopenToast == nil)

        store.send(.confirmCloseOrReopen(taskID: issueCard.id, isClosing: true, reason: .completed))
        #expect(store.closeReopenConfirmation != nil)
        #expect(store.undoReopenToast == nil)

        let submitting = AppDisplaySnapshot(
            auth: .signedIn(AuthenticatedUser(login: "abraham")),
            activeScope: .organization(login: "acme-org"),
            workspaces: [],
            workspaceState: .initial,
            actionState: .submitting(label: "Closing #884..."),
            activityLog: ActivityLogSnapshot()
        )
        store.commit(submitting)
        #expect(store.closeReopenConfirmation != nil)
        #expect(store.undoReopenToast == nil)
        // Dismissal is guarded while submitting.
        store.closeCloseReopenConfirmation()
        #expect(store.closeReopenConfirmation != nil)

        let failed = AppDisplaySnapshot(
            auth: .signedIn(AuthenticatedUser(login: "abraham")),
            activeScope: .organization(login: "acme-org"),
            workspaces: [],
            workspaceState: .initial,
            actionState: .failed(ActionErrorDisplay(message: "HTTP 403: Forbidden"), preservedDraft: nil),
            activityLog: ActivityLogSnapshot()
        )
        store.commit(failed)
        #expect(store.closeReopenConfirmation != nil)
        #expect(store.undoReopenToast == nil)
        #expect(store.actionState(for: .closeReopen) == failed.actionState)
        // Unrelated overlays do not receive Close/Reopen errors.
        #expect(store.actionState(for: .inlineComposer) == .idle)

        let succeeded = AppDisplaySnapshot(
            auth: .signedIn(AuthenticatedUser(login: "abraham")),
            activeScope: .organization(login: "acme-org"),
            workspaces: [],
            workspaceState: .initial,
            actionState: .succeeded(SuccessFeedback(message: "Closed #884", undoLabel: "Undo / Reopen")),
            activityLog: ActivityLogSnapshot()
        )
        store.commit(succeeded)
        #expect(store.closeReopenConfirmation == nil)
        #expect(store.undoReopenToast?.taskID == issueCard.id)
        #expect(store.undoReopenToast?.message == "Closed #884")
    }

    @Test("Cancelling a failed composer resets ActionState, and card-level Mark Done does not dismiss open overlays")
    @MainActor
    func staleActionStateResetAndOverlayIsolation() {
        final class IntentBox: @unchecked Sendable {
            var intents: [UIIntent] = []
        }
        let box = IntentBox()
        let store = AppUIStore { box.intents.append($0) }
        let prCard = makeCard(kind: .pullRequest, number: 418)

        store.openInlineComposer(for: prCard, mode: .commentOnly)
        store.send(.submitComment(taskID: prCard.id, body: "Draft"))
        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(AuthenticatedUser(login: "abraham")),
                activeScope: .organization(login: "acme-org"),
                workspaces: [],
                workspaceState: .initial,
                actionState: .failed(ActionErrorDisplay(message: "HTTP 422"), preservedDraft: "Draft"),
                activityLog: ActivityLogSnapshot()
            )
        )

        store.closeInlineComposer()
        #expect(store.inlineComposer == nil)
        #expect(box.intents.last == .resetActionState)

        // Reset to idle, open composer, then simulate card-level Mark Done succeeding: composer must stay open.
        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(AuthenticatedUser(login: "abraham")),
                activeScope: .organization(login: "acme-org"),
                workspaces: [],
                workspaceState: .initial,
                actionState: .idle,
                activityLog: ActivityLogSnapshot()
            )
        )
        store.openInlineComposer(for: prCard, mode: .commentOnly)
        store.updateInlineComposerDraft("In-progress comment")
        store.send(.markNotificationDone(taskID: prCard.id))
        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(AuthenticatedUser(login: "abraham")),
                activeScope: .organization(login: "acme-org"),
                workspaces: [],
                workspaceState: .initial,
                actionState: .succeeded(SuccessFeedback(message: "Marked done")),
                activityLog: ActivityLogSnapshot()
            )
        )
        #expect(store.inlineComposer?.draftText == "In-progress comment")
    }

    @Test("Esc prompts before discarding an unsaved composer draft and closes immediately when the draft is blank")
    @MainActor
    func escapePromptsBeforeDiscardingDraft() {
        let store = AppUIStore { _ in }
        let card = makeCard(kind: .issue, number: 101)

        store.openInlineComposer(for: card, mode: .commentOnly)
        store.updateInlineComposerDraft("  \n")
        store.dismissAllOverlays()
        #expect(store.inlineComposer == nil)
        #expect(store.isDiscardDraftConfirmationPresented == false)

        store.openInlineComposer(for: card, mode: .commentOnly)
        store.updateInlineComposerDraft("Half-written reply")
        store.setSnoozePopoverPresented(true)
        store.dismissAllOverlays()
        #expect(store.isDiscardDraftConfirmationPresented)
        #expect(store.inlineComposer?.draftText == "Half-written reply")
        #expect(store.isSnoozePopoverPresented)

        store.cancelDiscardDraft()
        #expect(store.isDiscardDraftConfirmationPresented == false)
        #expect(store.inlineComposer?.draftText == "Half-written reply")

        store.dismissAllOverlays()
        store.confirmDiscardDraft()
        #expect(store.isDiscardDraftConfirmationPresented == false)
        #expect(store.inlineComposer == nil)
        #expect(store.isSnoozePopoverPresented == false)

        // A pending prompt never resurfaces once its composer closes another way.
        store.openInlineComposer(for: card, mode: .commentOnly)
        store.updateInlineComposerDraft("Another draft")
        store.dismissAllOverlays()
        store.closeInlineComposer()
        store.openInlineComposer(for: card, mode: .commentOnly)
        #expect(store.isDiscardDraftConfirmationPresented == false)
    }

    @Test(
        "Composer modes and close reasons map to the domain requests sent to GitHub",
        arguments: [
            (InlineComposerMode.approve, ReviewEvent.approve),
            (.requestChanges, .requestChanges),
            (.commentOnly, .comment),
        ]
    )
    func composerModesMapToReviewEvents(mode: InlineComposerMode, event: ReviewEvent) {
        #expect(mode.reviewEvent == event)
        #expect(CloseReasonOption.completed.issueStateReason == .completed)
        #expect(CloseReasonOption.notPlanned.issueStateReason == .notPlanned)
    }

    @Test(
        "Failures no overlay renders (snooze, Settings actions) surface as a banner; composer failures stay in the composer"
    )
    @MainActor
    func unhandledActionFailureBanner() {
        let store = AppUIStore { _ in }
        let prCard = makeCard(kind: .pullRequest, number: 418)
        func commit(_ actionState: ActionState) {
            store.commit(
                AppDisplaySnapshot(
                    auth: .signedIn(AuthenticatedUser(login: "abraham")),
                    activeScope: .organization(login: "acme-org"),
                    workspaces: [],
                    workspaceState: .initial,
                    actionState: actionState,
                    activityLog: ActivityLogSnapshot()
                )
            )
        }
        let snoozeError = ActionErrorDisplay(message: "Couldn't snooze “Fix race”: disk I/O error")

        store.send(.snoozeFocusedTask(taskID: prCard.id, until: Date(timeIntervalSince1970: 1_700_003_600)))
        commit(.failed(snoozeError, preservedDraft: nil))
        #expect(store.unhandledActionFailure == snoozeError)

        commit(.idle)
        store.openInlineComposer(for: prCard, mode: .commentOnly)
        store.send(.submitComment(taskID: prCard.id, body: "Draft"))
        commit(.failed(ActionErrorDisplay(message: "HTTP 422"), preservedDraft: "Draft"))
        #expect(store.unhandledActionFailure == nil)

        store.send(.signOut)
        commit(.failed(ActionErrorDisplay(message: "Couldn't remove your GitHub token"), preservedDraft: nil))
        #expect(store.unhandledActionFailure?.message == "Couldn't remove your GitHub token")
    }

    @Test("Copilot delegation handles probe errors, retry, repo switches, standalone repo loading, and branches")
    @MainActor
    func copilotErrorRetryRepoSwitchAndStandalone() {
        final class IntentBox: @unchecked Sendable {
            var intents: [UIIntent] = []
        }
        let box = IntentBox()
        let store = AppUIStore { box.intents.append($0) }

        // Standalone open with no card requests workspace repositories.
        store.openCopilotDelegation(for: nil)
        #expect(store.copilotDelegation?.isLoadingRepositories == true)
        #expect(box.intents == [.loadCopilotRepositories])

        // Applying workspace repositories selects first repo and probes capability.
        store.applyCopilotRepositories(["acme-org/payments", "acme-org/api"])
        #expect(store.copilotDelegation?.isLoadingRepositories == false)
        #expect(store.copilotDelegation?.targetRepository == "acme-org/payments")
        #expect(store.copilotDelegation?.availability == .checking)
        #expect(box.intents.last == .prepareCopilotDelegation(owner: "acme-org", repo: "payments"))

        // Probe error transitions cleanly out of .checking and supports retry.
        store.applyCopilotCapabilityError(repoFullName: "acme-org/payments", message: "HTTP 503: Unavailable")
        #expect(
            store.copilotDelegation?.availability
                == .failed(repoFullName: "acme-org/payments", message: "HTTP 503: Unavailable"))

        store.retryCopilotCapabilityCheck()
        #expect(store.copilotDelegation?.availability == .checking)
        #expect(box.intents.last == .prepareCopilotDelegation(owner: "acme-org", repo: "payments"))

        // Capability with branches populates availableBranches with defaultBranch first.
        store.applyCopilotCapability(
            RepoCapability(
                repoFullName: "acme-org/payments",
                copilotAvailable: true,
                defaultBranch: "main",
                customAgents: ["reviewer"],
                branches: ["develop", "main", "release"]
            )
        )
        #expect(store.copilotDelegation?.availability == .available)
        #expect(store.copilotDelegation?.availableBranches == ["main", "develop", "release"])

        // Switching target repository re-probes capability and clears stale custom agents.
        store.selectCopilotRepository("acme-org/api")
        #expect(store.copilotDelegation?.targetRepository == "acme-org/api")
        #expect(store.copilotDelegation?.customAgent.isEmpty == true)
        #expect(store.copilotDelegation?.availableCustomAgents.isEmpty == true)
        #expect(store.copilotDelegation?.availability == .checking)
        #expect(box.intents.last == .prepareCopilotDelegation(owner: "acme-org", repo: "api"))
    }

    @Test("Snoozed items build off-main, sync into AppUIStore, and animationsEnabled maps into Motion.isReduced")
    @MainActor
    func snoozedItemsAndAnimationsEnabledPreference() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let inputs = [
            SnoozedTaskInput(
                id: TaskCanonicalID("issue:acme-org/api#2"),
                title: "Later task",
                scopeTitle: "acme-org",
                snoozedUntil: now.addingTimeInterval(7_500)
            ),
            SnoozedTaskInput(
                id: TaskCanonicalID("issue:acme-org/api#1"),
                title: "Sooner task",
                scopeTitle: "acme-org",
                snoozedUntil: now.addingTimeInterval(1_800)
            ),
        ]
        let built = await Task.detached {
            DisplaySnapshotBuilder().buildSnoozedItems(inputs, now: now)
        }.value

        #expect(built.map(\.title) == ["Sooner task", "Later task"])
        #expect(built[0].remainingText == "30m")
        #expect(built[1].remainingText == "2h 5m")

        let store = AppUIStore { _ in }
        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(AuthenticatedUser(login: "abraham")),
                activeScope: .organization(login: "acme-org"),
                workspaces: [],
                workspaceState: .initial,
                actionState: .idle,
                activityLog: ActivityLogSnapshot(),
                preferences: AppPreferences(animationsEnabled: false),
                snoozedItems: built
            )
        )
        #expect(store.snoozedItems == built)
        #expect(
            Motion.isReduced(systemReduceMotion: false, animationsEnabled: store.snapshot.preferences.animationsEnabled)
        )
        #expect(!Motion.isReduced(systemReduceMotion: false, animationsEnabled: true))
        #expect(Motion.isReduced(systemReduceMotion: true, animationsEnabled: true))

        // PartialWarningBanner supports optional inline failure retry action.
        _ = PartialWarningBanner(
            title: "Sync failed",
            warnings: [PartialWarning(id: "f1", source: "sync", message: "Offline")],
            retryLabel: "Try Again",
            onRetry: {},
            onDetails: {},
            onDismiss: {}
        )
    }

    @Test("Merge sheet opens only for mergeable PRs, preselects the default method, and closes after merging")
    @MainActor
    func mergeConfirmationFlow() {
        final class IntentBox: @unchecked Sendable {
            var intents: [UIIntent] = []
        }
        let box = IntentBox()
        let store = AppUIStore { box.intents.append($0) }
        let blocked = makeCard(kind: .pullRequest, number: 417)
        let mergeable = FocusCardSnapshot(
            id: TaskCanonicalID("pr:acme-org/payments#418"),
            kind: .pullRequest,
            kindLabel: "PR #418",
            repositoryFullName: "acme-org/payments",
            number: 418,
            title: "Fix race",
            url: URL(string: "https://github.com/acme-org/payments/pull/418")!,
            canMerge: true,
            reasons: [],
            sourceLabels: [],
            hasUnreadNotification: false
        )

        store.openMergeConfirmation(for: blocked)
        #expect(store.mergeConfirmation == nil)

        store.openMergeConfirmation(for: mergeable)
        #expect(store.mergeConfirmation?.availability == .loading)
        #expect(
            box.intents.last
                == .preparePullRequestMerge(taskID: mergeable.id, owner: "acme-org", repo: "payments", number: 418))
        #expect(store.mergeConfirmation?.confirmIntent == nil)

        let options = PullRequestMergeOptions(
            allowedMethods: [.merge, .squash], defaultMethod: .squash, headSHA: "abc")
        store.applyMergeOptions(options, for: blocked.id)
        #expect(store.mergeConfirmation?.availability == .loading)
        store.applyMergeOptions(options, for: mergeable.id)
        #expect(store.mergeConfirmation?.selectedMethod == .squash)
        store.setMergeMethod(.rebase)
        #expect(store.mergeConfirmation?.selectedMethod == .squash)
        store.setMergeMethod(.merge)

        guard let intent = store.mergeConfirmation?.confirmIntent else {
            Issue.record("Expected a confirm intent once options loaded and a method was chosen")
            return
        }
        #expect(intent == .confirmMerge(taskID: mergeable.id, method: .merge, expectedHeadSHA: "abc"))
        store.send(intent)
        #expect(store.activeActionOverlay == .merge)
        store.commit(
            AppDisplaySnapshot(
                auth: .signedIn(AuthenticatedUser(login: "abraham")),
                activeScope: .organization(login: "acme-org"),
                workspaces: [],
                workspaceState: .initial,
                actionState: .succeeded(SuccessFeedback(message: "Merged #418")),
                activityLog: ActivityLogSnapshot()
            )
        )
        #expect(store.mergeConfirmation == nil)
        #expect(store.undoReopenToast == nil)
    }
}
