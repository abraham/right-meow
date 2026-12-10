package import Domain
package import Foundation
package import Observation

package enum UIIntent: Equatable, Sendable {
    case retryStartup
    case startDeviceSignIn
    case signInWithToken(String)
    case cancelSignIn
    case copyDeviceCode
    case openDeviceVerificationPage
    case signOut
    case selectWorkspace(WorkspaceScope)
    case refreshWorkspace
    case updateRankingPolicy(RankingPolicy)
    case updatePreferences(AppPreferences)
    case clearLocalCache
    case unsnoozeAll
    case toggleSidebar
    case selectActivityFilter(ActivityFilter)
    case copyActivityLog
    case clearActivityLog
    case skipFocusedTask
    case unskipAllTasks
    case openExternalURL(URL)
    case copyText(String)
    case submitComment(taskID: TaskCanonicalID, body: String)
    case submitPRReview(taskID: TaskCanonicalID, event: ReviewEvent, body: String)
    case confirmCloseOrReopen(taskID: TaskCanonicalID, isClosing: Bool, reason: IssueStateReason?)
    case preparePullRequestMerge(taskID: TaskCanonicalID, owner: String, repo: String, number: Int)
    case confirmMerge(taskID: TaskCanonicalID, method: MergeMethod, expectedHeadSHA: String)
    case approveWorkflows(taskID: TaskCanonicalID)
    case undoCloseReopen(taskID: TaskCanonicalID)
    case markNotificationDone(taskID: TaskCanonicalID)
    case prepareCopilotDelegation(owner: String, repo: String)
    case loadCopilotRepositories
    case submitCopilotDelegation(CopilotDelegationSubmission)
    case snoozeFocusedTask(taskID: TaskCanonicalID, until: Date)
    case unsnoozeTask(TaskCanonicalID)
    case resetActionState
}

package enum ActiveActionOverlay: Equatable, Sendable {
    case inlineComposer
    case closeReopen
    case merge
    case copilotDelegation
    case cardInlineAction
}

package struct TokenSignInFormState: Equatable, Sendable {
    package var isExpanded = false
    package var draft = ""
    /// Awaiting GitHub verification; cleared when auth changes or the attempt fails.
    package var isVerifying = false
    package var didAttempt = false

    package init() {}
}

/// Thin @MainActor store holding fine-grained immutable pre-formatted slices and lightweight UI overlay state.
@MainActor
@Observable
package final class AppUIStore {
    package private(set) var auth: AuthState = .unknown
    package private(set) var activeScope: WorkspaceScope?
    package private(set) var workspaces: [WorkspaceSummary] = []
    package private(set) var workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay> = .initial
    package private(set) var actionState: ActionState = .idle
    package private(set) var activityLog: ActivityLogSnapshot = ActivityLogSnapshot()
    package private(set) var isActivitySidebarVisible: Bool = false
    package private(set) var eventStreams: EventStreamsSnapshot = .initial
    package private(set) var preferences: AppPreferences = .default
    package private(set) var activeActionOverlay: ActiveActionOverlay?
    package private(set) var startupFailure: StartupFailureDisplay?
    package private(set) var isRetryingStartup: Bool = false

    package private(set) var dismissedWarningSignature: String?
    package private(set) var isWorkspaceSwitcherPresented: Bool = false
    package private(set) var isEventStreamsPopoverPresented: Bool = false
    package private(set) var didRecentlyCopyDeviceCode: Bool = false
    /// Advanced bring-your-own-token sign-in form on the onboarding screen; reset (dropping the token) once signed in.
    package private(set) var tokenSignIn = TokenSignInFormState()
    package private(set) var didRecentlyCopyText: Bool = false

    // Screens 9–12 transient overlay state
    package private(set) var inlineComposer: InlineComposerState?
    /// Composer whose unsaved draft Esc asked to discard; the prompt only shows while that composer is still open.
    private var pendingDraftDiscardTaskID: TaskCanonicalID?
    package private(set) var closeReopenConfirmation: CloseReopenConfirmationState?
    package private(set) var mergeConfirmation: MergeConfirmationState?
    package private(set) var undoReopenToast: UndoReopenToastState?
    package private(set) var copilotDelegation: CopilotDelegationSheetState?
    package private(set) var isSnoozePopoverPresented: Bool = false
    package private(set) var isScoreBreakdownPresented: Bool = false
    package private(set) var isManageSnoozedPresented: Bool = false
    package private(set) var snoozedItems: [SnoozedItemDisplay] = []
    package private(set) var expandedActivityEntryIDs: Set<UUID> = []
    package private(set) var didRecentlyCopyActivityLog: Bool = false

    private let dispatchHandler: @Sendable (UIIntent) -> Void
    private var copyResetTask: Task<Void, Never>?
    private var textCopyResetTask: Task<Void, Never>?
    private var activityCopyResetTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    package init(dispatchHandler: @escaping @Sendable (UIIntent) -> Void) {
        self.dispatchHandler = dispatchHandler
    }

    package var isSignedIn: Bool {
        if case .signedIn = auth {
            return true
        }
        return false
    }

    package var snapshot: AppDisplaySnapshot {
        AppDisplaySnapshot(
            auth: auth,
            activeScope: activeScope,
            workspaces: workspaces,
            workspaceState: workspaceState,
            actionState: actionState,
            activityLog: activityLog,
            eventStreams: eventStreams,
            preferences: preferences,
            snoozedItems: snoozedItems
        )
    }

    package func actionState(for overlay: ActiveActionOverlay) -> ActionState {
        if activeActionOverlay == overlay || activeActionOverlay == nil {
            return actionState
        }
        return .idle
    }

    /// A failed action that no open overlay renders (snooze, mark done, sign out, clear cache, ...), shown as a banner.
    package var unhandledActionFailure: ActionErrorDisplay? {
        guard case .failed(let error, _) = actionState else { return nil }
        switch activeActionOverlay {
        case nil, .cardInlineAction:
            return error
        case .inlineComposer, .closeReopen, .merge, .copilotDelegation:
            return nil
        }
    }

    package var isSubmittingAction: Bool {
        if case .submitting = actionState {
            return true
        }
        return false
    }

    package func commit(_ newSnapshot: AppDisplaySnapshot) {
        let transitionedToSucceeded: Bool
        if case .succeeded = newSnapshot.actionState, actionState != newSnapshot.actionState {
            transitionedToSucceeded = true
        } else {
            transitionedToSucceeded = false
        }

        if tokenSignIn.isVerifying {
            let didFail: Bool
            if case .failed = newSnapshot.actionState, actionState != newSnapshot.actionState {
                didFail = true
            } else {
                didFail = false
            }
            if didFail || auth != newSnapshot.auth {
                tokenSignIn.isVerifying = false
            }
        }
        if case .signedIn = newSnapshot.auth, tokenSignIn != TokenSignInFormState() {
            tokenSignIn = TokenSignInFormState()
        }

        if auth != newSnapshot.auth {
            auth = newSnapshot.auth
        }
        if activeScope != newSnapshot.activeScope {
            activeScope = newSnapshot.activeScope
        }
        if workspaces != newSnapshot.workspaces {
            workspaces = newSnapshot.workspaces
        }
        if workspaceState != newSnapshot.workspaceState {
            workspaceState = newSnapshot.workspaceState
        }
        if actionState != newSnapshot.actionState {
            actionState = newSnapshot.actionState
        }
        if activityLog != newSnapshot.activityLog {
            activityLog = newSnapshot.activityLog
        }
        if isActivitySidebarVisible != newSnapshot.activityLog.isVisible {
            isActivitySidebarVisible = newSnapshot.activityLog.isVisible
        }
        if eventStreams != newSnapshot.eventStreams {
            eventStreams = newSnapshot.eventStreams
        }
        if preferences != newSnapshot.preferences {
            preferences = newSnapshot.preferences
        }
        if snoozedItems != newSnapshot.snoozedItems {
            snoozedItems = newSnapshot.snoozedItems
        }

        // Preserve inline composer draft on `.failed`; dismiss only the matching overlay on `.succeeded`.
        if transitionedToSucceeded {
            switch activeActionOverlay {
            case .inlineComposer:
                inlineComposer = nil
            case .closeReopen:
                if let confirmation = closeReopenConfirmation {
                    if confirmation.isClosing {
                        let label = confirmation.number.map { "#\($0)" } ?? confirmation.entityWord
                        showUndoReopenToast(for: confirmation.taskID, label: label)
                    }
                    closeReopenConfirmation = nil
                }
            case .merge:
                mergeConfirmation = nil
            case .copilotDelegation:
                copilotDelegation = nil
            case .cardInlineAction:
                break
            case nil:
                if let confirmation = closeReopenConfirmation, confirmation.isClosing {
                    let label = confirmation.number.map { "#\($0)" } ?? confirmation.entityWord
                    showUndoReopenToast(for: confirmation.taskID, label: label)
                }
                inlineComposer = nil
                closeReopenConfirmation = nil
                mergeConfirmation = nil
                copilotDelegation = nil
            }
            activeActionOverlay = nil
        } else if newSnapshot.actionState == .idle && activeActionOverlay != nil {
            activeActionOverlay = nil
        }
    }

    /// Shows (or clears, when `nil`) the full-window storage recovery screen.
    package func presentStartupFailure(_ failure: StartupFailureDisplay?) {
        startupFailure = failure
        isRetryingStartup = false
    }

    /// Opens the Activity Log sidebar filtered to errors and warnings.
    package func openActivityLogErrors() {
        send(.selectActivityFilter(.errors))
        if !isActivitySidebarVisible {
            send(.toggleSidebar)
        }
    }

    package func dismissWarnings(signature: String) {
        dismissedWarningSignature = signature
    }

    package func toggleWorkspaceSwitcher() {
        setWorkspaceSwitcherPresented(!isWorkspaceSwitcherPresented)
    }

    package func setWorkspaceSwitcherPresented(_ presented: Bool) {
        if presented {
            isEventStreamsPopoverPresented = false
        }
        isWorkspaceSwitcherPresented = presented
    }

    package func toggleEventStreamsPopover() {
        setEventStreamsPopoverPresented(!isEventStreamsPopoverPresented)
    }

    package func setEventStreamsPopoverPresented(_ presented: Bool) {
        if presented {
            isWorkspaceSwitcherPresented = false
        }
        isEventStreamsPopoverPresented = presented
    }

    package func setSnoozePopoverPresented(_ presented: Bool) {
        isSnoozePopoverPresented = presented
    }

    package func setScoreBreakdownPresented(_ presented: Bool) {
        isScoreBreakdownPresented = presented
    }

    package func toggleSnoozePopover() {
        isSnoozePopoverPresented.toggle()
    }

    package func setManageSnoozedPresented(_ presented: Bool) {
        isManageSnoozedPresented = presented
    }

    package var isDiscardDraftConfirmationPresented: Bool {
        pendingDraftDiscardTaskID != nil && pendingDraftDiscardTaskID == inlineComposer?.taskID
    }

    /// Esc: closes every sheet, popover, and composer. Overlays that are mid-submit stay open, and a composer
    /// holding an unsaved draft asks for confirmation (`confirmDiscardDraft` / `cancelDiscardDraft`) first.
    package func dismissAllOverlays() {
        if let composer = inlineComposer, !(activeActionOverlay == .inlineComposer && isSubmittingAction),
            !composer.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            pendingDraftDiscardTaskID = composer.taskID
            return
        }
        dismissAllOverlaysDiscardingDraft()
    }

    package func confirmDiscardDraft() {
        pendingDraftDiscardTaskID = nil
        dismissAllOverlaysDiscardingDraft()
    }

    package func cancelDiscardDraft() {
        pendingDraftDiscardTaskID = nil
    }

    private func dismissAllOverlaysDiscardingDraft() {
        closeInlineComposer()
        closeCloseReopenConfirmation()
        closeMergeConfirmation()
        closeCopilotDelegation()
        isWorkspaceSwitcherPresented = false
        isEventStreamsPopoverPresented = false
        isSnoozePopoverPresented = false
        isScoreBreakdownPresented = false
        isManageSnoozedPresented = false
    }

    package func openInlineComposer(for card: FocusCardSnapshot, mode: InlineComposerMode) {
        let header =
            card.kind == .pullRequest
            ? "PR REVIEW · \(card.kindLabel)"
            : "COMMENT · \(card.kindLabel)"
        let resolvedMode: InlineComposerMode = card.kind == .pullRequest ? mode : .commentOnly
        if var existing = inlineComposer, existing.taskID == card.id {
            existing.mode = resolvedMode
            inlineComposer = existing
        } else {
            resetStaleActionStateIfNeeded(for: .inlineComposer)
            pendingDraftDiscardTaskID = nil
            inlineComposer = InlineComposerState(
                taskID: card.id,
                headerTitle: header,
                isPR: card.kind == .pullRequest,
                mode: resolvedMode
            )
        }
    }

    package func setInlineComposerMode(_ mode: InlineComposerMode) {
        inlineComposer?.mode = mode
    }

    package func updateInlineComposerDraft(_ text: String) {
        inlineComposer?.draftText = text
    }

    package func closeInlineComposer() {
        guard !(activeActionOverlay == .inlineComposer && isSubmittingAction) else { return }
        inlineComposer = nil
        pendingDraftDiscardTaskID = nil
        resetStaleActionStateIfNeeded(for: .inlineComposer)
    }

    package func openCloseReopenConfirmation(for card: FocusCardSnapshot) {
        resetStaleActionStateIfNeeded(for: .closeReopen)
        closeReopenConfirmation = CloseReopenConfirmationState(
            taskID: card.id,
            kind: card.kind,
            number: card.number,
            title: card.title,
            repositoryFullName: card.repositoryFullName,
            isClosing: card.isOpen
        )
    }

    package func setCloseReason(_ reason: CloseReasonOption) {
        closeReopenConfirmation?.issueCloseReason = reason
    }

    package func closeCloseReopenConfirmation() {
        guard !(activeActionOverlay == .closeReopen && isSubmittingAction) else { return }
        closeReopenConfirmation = nil
        resetStaleActionStateIfNeeded(for: .closeReopen)
    }

    /// Opens the merge sheet and loads the repo's merge options (allowed methods, default, head commit).
    package func openMergeConfirmation(for card: FocusCardSnapshot) {
        guard card.canMerge, let number = card.number else { return }
        resetStaleActionStateIfNeeded(for: .merge)
        mergeConfirmation = MergeConfirmationState(
            taskID: card.id,
            number: number,
            title: card.title,
            repositoryFullName: card.repositoryFullName
        )
        requestMergeOptions()
    }

    package func retryMergeOptions() {
        guard mergeConfirmation != nil else { return }
        mergeConfirmation?.availability = .loading
        requestMergeOptions()
    }

    package func applyMergeOptions(_ options: PullRequestMergeOptions, for taskID: TaskCanonicalID) {
        guard mergeConfirmation?.taskID == taskID else { return }
        mergeConfirmation?.availability = .ready(options)
        mergeConfirmation?.selectedMethod = options.defaultMethod
    }

    package func applyMergeOptionsError(_ message: String, for taskID: TaskCanonicalID) {
        guard mergeConfirmation?.taskID == taskID else { return }
        mergeConfirmation?.availability = .failed(message: message)
    }

    package func setMergeMethod(_ method: MergeMethod) {
        guard mergeConfirmation?.allowedMethods.contains(method) == true else { return }
        mergeConfirmation?.selectedMethod = method
    }

    package func closeMergeConfirmation() {
        guard !(activeActionOverlay == .merge && isSubmittingAction) else { return }
        mergeConfirmation = nil
        resetStaleActionStateIfNeeded(for: .merge)
    }

    private func requestMergeOptions() {
        guard let state = mergeConfirmation else { return }
        let parts = state.repositoryFullName.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else {
            mergeConfirmation?.availability = .failed(message: "Unrecognized repository \(state.repositoryFullName)")
            return
        }
        send(.preparePullRequestMerge(taskID: state.taskID, owner: parts[0], repo: parts[1], number: state.number))
    }

    package func showUndoReopenToast(for taskID: TaskCanonicalID, label: String, duration: Duration = .seconds(5)) {
        undoReopenToast = UndoReopenToastState(taskID: taskID, message: "Closed \(label)")
        toastDismissTask?.cancel()
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.undoReopenToast = nil
        }
    }

    package func dismissUndoReopenToast() {
        toastDismissTask?.cancel()
        undoReopenToast = nil
    }

    package func openCopilotDelegation(
        for card: FocusCardSnapshot? = nil,
        availability: CopilotDelegationAvailability = .checking,
        availableRepositories: [String] = [],
        availableBranches: [String] = ["main"],
        availableCustomAgents: [String] = []
    ) {
        resetStaleActionStateIfNeeded(for: .copilotDelegation)
        let defaultRepo = card?.repositoryFullName ?? availableRepositories.first ?? ""
        let issueNumber = (card?.kind == .issue) ? card?.number : nil
        let mode: CopilotDelegationMode = issueNumber.map { .assignIssue(issueNumber: $0) } ?? .standaloneTask
        let shouldLoadWorkspaceRepos = availableRepositories.isEmpty && defaultRepo.isEmpty
        copilotDelegation = CopilotDelegationSheetState(
            taskID: card?.id,
            issueNumber: issueNumber,
            mode: mode,
            targetRepository: defaultRepo,
            availableRepositories: availableRepositories.isEmpty
                ? [defaultRepo].filter { !$0.isEmpty } : availableRepositories,
            baseBranch: availableBranches.first ?? "main",
            availableBranches: availableBranches,
            availableCustomAgents: availableCustomAgents,
            availability: defaultRepo.isEmpty ? .available : availability,
            isLoadingRepositories: shouldLoadWorkspaceRepos
        )

        if availability == .checking, !defaultRepo.isEmpty {
            probeCopilotCapability(for: defaultRepo)
        } else if shouldLoadWorkspaceRepos {
            send(.loadCopilotRepositories)
        }
    }

    package func updateCopilotDelegation(_ mutate: (inout CopilotDelegationSheetState) -> Void) {
        guard var updated = copilotDelegation else { return }
        mutate(&updated)
        copilotDelegation = updated
    }

    package func closeCopilotDelegation() {
        guard !(activeActionOverlay == .copilotDelegation && isSubmittingAction) else { return }
        copilotDelegation = nil
        resetStaleActionStateIfNeeded(for: .copilotDelegation)
    }

    package func selectCopilotRepository(_ repoFullName: String) {
        guard var current = copilotDelegation else { return }
        let trimmed = repoFullName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current.targetRepository.caseInsensitiveCompare(trimmed) != .orderedSame else { return }
        current.targetRepository = trimmed
        current.customAgent = ""
        current.availableCustomAgents = []
        current.isConfirmed = false
        if !trimmed.isEmpty
            && !current.availableRepositories.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
        {
            current.availableRepositories.append(trimmed)
        }
        current.availability = trimmed.isEmpty ? .available : .checking
        copilotDelegation = current
        if !trimmed.isEmpty {
            probeCopilotCapability(for: trimmed)
        }
    }

    package func retryCopilotCapabilityCheck() {
        guard var current = copilotDelegation else { return }
        let repo = current.targetRepository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return }
        current.availability = .checking
        copilotDelegation = current
        probeCopilotCapability(for: repo)
    }

    package func applyCopilotRepositories(_ repositories: [String]) {
        guard var current = copilotDelegation else { return }
        current.isLoadingRepositories = false
        var seen: Set<String> = []
        var merged: [String] = []
        for candidate in current.availableRepositories + repositories {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                merged.append(trimmed)
            }
        }
        current.availableRepositories = merged

        if current.targetRepository.isEmpty, let first = merged.first {
            current.targetRepository = first
            current.availability = .checking
            copilotDelegation = current
            probeCopilotCapability(for: first)
            return
        }
        copilotDelegation = current
    }

    package func applyCopilotCapability(_ capability: RepoCapability) {
        guard var current = copilotDelegation else { return }
        guard current.targetRepository.caseInsensitiveCompare(capability.repoFullName) == .orderedSame else {
            return
        }
        if capability.copilotAvailable {
            current.availability = .available
            let defaultBranch = capability.defaultBranch ?? capability.branches.first ?? "main"
            current.baseBranch = defaultBranch
            var seenBranches: Set<String> = []
            var mergedBranches: [String] = []
            for branch in [defaultBranch] + capability.branches + current.availableBranches {
                let trimmed = branch.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if seenBranches.insert(trimmed).inserted {
                    mergedBranches.append(trimmed)
                }
            }
            current.availableBranches = mergedBranches
            current.availableCustomAgents = capability.customAgents
        } else {
            let settingsURL =
                URL(string: "https://github.com/\(capability.repoFullName)/settings/copilot/coding_agent")
                ?? URL(string: "https://github.com/\(capability.repoFullName)/settings")!
            current.availability = .unavailable(repoFullName: capability.repoFullName, settingsURL: settingsURL)
        }
        copilotDelegation = current
    }

    package func applyCopilotCapabilityError(repoFullName: String, message: String) {
        guard var current = copilotDelegation else { return }
        guard current.targetRepository.caseInsensitiveCompare(repoFullName) == .orderedSame else {
            return
        }
        current.availability = .failed(repoFullName: repoFullName, message: message)
        copilotDelegation = current
    }

    private func probeCopilotCapability(for repoFullName: String) {
        let parts = repoFullName.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
            send(.prepareCopilotDelegation(owner: parts[0], repo: parts[1]))
        }
    }

    private func resetStaleActionStateIfNeeded(for source: ActiveActionOverlay) {
        if activeActionOverlay == source {
            activeActionOverlay = nil
        }
        switch actionState {
        case .idle, .submitting:
            break
        case .confirming, .succeeded, .failed:
            send(.resetActionState)
        }
    }

    package func markDeviceCodeCopied() {
        didRecentlyCopyDeviceCode = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            self?.didRecentlyCopyDeviceCode = false
        }
    }

    package func toggleTokenSignInPanel() {
        tokenSignIn.isExpanded.toggle()
    }

    package func updateTokenDraft(_ draft: String) {
        tokenSignIn.draft = draft
    }

    package func markTextCopied() {
        didRecentlyCopyText = true
        textCopyResetTask?.cancel()
        textCopyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            self?.didRecentlyCopyText = false
        }
    }

    package func collapseAllActivityEntries() {
        expandedActivityEntryIDs.removeAll()
    }

    package func toggleExpandedActivityEntry(_ id: UUID) {
        if expandedActivityEntryIDs.contains(id) {
            expandedActivityEntryIDs.remove(id)
        } else {
            expandedActivityEntryIDs.insert(id)
        }
    }

    package func markActivityLogCopied() {
        didRecentlyCopyActivityLog = true
        activityCopyResetTask?.cancel()
        activityCopyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            self?.didRecentlyCopyActivityLog = false
        }
    }

    package func send(_ intent: UIIntent) {
        switch intent {
        case .retryStartup:
            isRetryingStartup = true
        case .copyDeviceCode, .openDeviceVerificationPage:
            markDeviceCodeCopied()
        case .copyText:
            markTextCopied()
        case .signInWithToken:
            tokenSignIn.isVerifying = true
            tokenSignIn.didAttempt = true
            activeActionOverlay = nil
        case .copyActivityLog:
            markActivityLogCopied()
        case .submitComment, .submitPRReview:
            activeActionOverlay = .inlineComposer
        case .confirmCloseOrReopen:
            activeActionOverlay = .closeReopen
        case .confirmMerge:
            activeActionOverlay = .merge
        case .submitCopilotDelegation:
            activeActionOverlay = .copilotDelegation
        case .markNotificationDone, .approveWorkflows:
            activeActionOverlay = .cardInlineAction
        case .snoozeFocusedTask, .unsnoozeTask, .unsnoozeAll, .signOut, .clearLocalCache, .clearActivityLog,
            .openExternalURL:
            activeActionOverlay = nil
        case .resetActionState:
            activeActionOverlay = nil
        default:
            break
        }
        dispatchHandler(intent)
    }
}
