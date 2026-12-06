import Foundation
import Testing
import Domain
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
        store.inlineComposer?.mode = .approve
        #expect(store.inlineComposer?.canSubmit == true)
        store.inlineComposer?.mode = .requestChanges
        store.inlineComposer?.draftText = "Please cancel the prior Task before swap."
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
        #expect(SnoozePreset.laterToday.targetDate(from: now, calendar: utc) == utc.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 16, minute: 0)))
        #expect(SnoozePreset.tomorrowMorning.targetDate(from: now, calendar: utc) == utc.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0)))
        #expect(SnoozePreset.nextWeek.targetDate(from: now, calendar: utc) == utc.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0)))
    }

    @Test("Screens 9–12 views construct cleanly across available, unavailable, submitting, and failed states")
    @MainActor
    func screensNineThroughTwelveConstruct() {
        let issueCard = makeCard(kind: .issue, number: 884)
        let composer = InlineComposerState(taskID: issueCard.id, headerTitle: "COMMENT · ISSUE #884", isPR: false, mode: .commentOnly, draftText: "Draft")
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
        _ = CloseReopenConfirmationSheet(state: confirm, actionState: .submitting(label: "Closing..."), onReasonChange: { _ in }, onConfirm: {}, onCancel: {})
        _ = UndoReopenToastView(toast: UndoReopenToastState(taskID: issueCard.id, message: "Closed #884"), onUndoReopen: {}, onDismiss: {})

        let unavailableCopilot = CopilotDelegationSheetState(
            targetRepository: "acme-org/payments",
            availability: .unavailable(repoFullName: "acme-org/payments", settingsURL: URL(string: "https://github.com/acme-org/payments/settings")!)
        )
        _ = CopilotDelegationSheet(state: unavailableCopilot, actionState: .idle, onUpdate: { _ in }, onSubmit: {}, onOpenSettingsURL: { _ in }, onDismiss: {})

        _ = SnoozePopoverView(snoozedCount: 3, onSelectPreset: { _ in }, onSkipSession: {}, onManageSnoozed: {})
        _ = ManageSnoozedSheet(
            items: [SnoozedItemDisplay(id: issueCard.id, title: issueCard.title, scopeTitle: "acme-org", remainingText: "52m")],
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
            RepoCapability(repoFullName: "other-org/other-repo", copilotAvailable: false, defaultBranch: "trunk", customAgents: [])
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
            RepoCapability(repoFullName: "acme-org/payments", copilotAvailable: false, defaultBranch: "main", customAgents: [])
        )
        if case .unavailable(let repo, let settingsURL) = store.copilotDelegation?.availability {
            #expect(repo == "acme-org/payments")
            #expect(settingsURL.absoluteString.contains("acme-org/payments/settings"))
        } else {
            Issue.record("Expected .unavailable fallback state")
        }
    }
}
