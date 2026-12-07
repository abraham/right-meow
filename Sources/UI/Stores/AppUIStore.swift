public import Foundation
public import Observation
public import Domain

public enum UIIntent: Equatable, Sendable {
    case retryStartup
    case startDeviceSignIn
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
    case openExternalURL(URL)
    case submitComment(taskID: TaskCanonicalID, body: String)
    case submitPRReview(taskID: TaskCanonicalID, mode: InlineComposerMode, body: String)
    case confirmCloseOrReopen(taskID: TaskCanonicalID, isClosing: Bool, reason: CloseReasonOption?)
    case undoCloseReopen(taskID: TaskCanonicalID)
    case markNotificationRead(taskID: TaskCanonicalID)
    case prepareCopilotDelegation(owner: String, repo: String)
    case loadCopilotRepositories
    case submitCopilotDelegation(CopilotDelegationSubmission)
    case snoozeFocusedTask(taskID: TaskCanonicalID, until: Date)
    case unsnoozeTask(TaskCanonicalID)
    case resetActionState
}

public enum ActiveActionOverlay: Equatable, Sendable {
    case inlineComposer
    case closeReopen
    case copilotDelegation
    case cardInlineAction
}

/// Thin @MainActor store holding fine-grained immutable pre-formatted slices and lightweight UI overlay state.
@MainActor
@Observable
public final class AppUIStore {
    public private(set) var auth: AuthState = .unknown
    public private(set) var activeScope: WorkspaceScope?
    public private(set) var workspaces: [WorkspaceSummary] = []
    public private(set) var workspaceState: AsyncState<FocusQueueSnapshot, UIErrorDisplay> = .initial
    public private(set) var actionState: ActionState = .idle
    public private(set) var activityLog: ActivityLogSnapshot = ActivityLogSnapshot()
    public private(set) var isActivitySidebarVisible: Bool = false
    public private(set) var preferences: AppPreferences = .default
    public private(set) var activeActionOverlay: ActiveActionOverlay?
    public private(set) var startupFailure: StartupFailureDisplay?
    public private(set) var isRetryingStartup: Bool = false

    public var dismissedWarningSignature: String?
    public var isWorkspaceSwitcherPresented: Bool = false
    public var didRecentlyCopyDeviceCode: Bool = false

    // Screens 9–12 transient overlay state
    public var inlineComposer: InlineComposerState?
    public var closeReopenConfirmation: CloseReopenConfirmationState?
    public var undoReopenToast: UndoReopenToastState?
    public var copilotDelegation: CopilotDelegationSheetState?
    public var isSnoozePopoverPresented: Bool = false
    public var isManageSnoozedPresented: Bool = false
    public var snoozedItems: [SnoozedItemDisplay] = []
    public var expandedActivityEntryIDs: Set<UUID> = []
    public var didRecentlyCopyActivityLog: Bool = false

    private let dispatchHandler: @Sendable (UIIntent) -> Void
    private var copyResetTask: Task<Void, Never>?
    private var activityCopyResetTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    public init(dispatchHandler: @escaping @Sendable (UIIntent) -> Void) {
        self.dispatchHandler = dispatchHandler
    }

    public var isSignedIn: Bool {
        if case .signedIn = auth {
            return true
        }
        return false
    }

    public var snapshot: AppDisplaySnapshot {
        AppDisplaySnapshot(
            auth: auth,
            activeScope: activeScope,
            workspaces: workspaces,
            workspaceState: workspaceState,
            actionState: actionState,
            activityLog: activityLog,
            preferences: preferences,
            snoozedItems: snoozedItems
        )
    }

    public func actionState(for overlay: ActiveActionOverlay) -> ActionState {
        if activeActionOverlay == overlay || activeActionOverlay == nil {
            return actionState
        }
        return .idle
    }

    /// A failed action that no open overlay renders (snooze, mark read, sign out, clear cache, ...), shown as a banner.
    public var unhandledActionFailure: ActionErrorDisplay? {
        guard case .failed(let error, _) = actionState else { return nil }
        switch activeActionOverlay {
        case nil, .cardInlineAction:
            return error
        case .inlineComposer, .closeReopen, .copilotDelegation:
            return nil
        }
    }

    public var isSubmittingAction: Bool {
        if case .submitting = actionState {
            return true
        }
        return false
    }

    public func commit(_ newSnapshot: AppDisplaySnapshot) {
        let transitionedToSucceeded: Bool
        if case .succeeded = newSnapshot.actionState, actionState != newSnapshot.actionState {
            transitionedToSucceeded = true
        } else {
            transitionedToSucceeded = false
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
                copilotDelegation = nil
            }
            activeActionOverlay = nil
        } else if newSnapshot.actionState == .idle && activeActionOverlay != nil {
            activeActionOverlay = nil
        }
    }

    /// Shows (or clears, when `nil`) the full-window storage recovery screen.
    public func presentStartupFailure(_ failure: StartupFailureDisplay?) {
        startupFailure = failure
        isRetryingStartup = false
    }

    /// Opens the Activity Log sidebar filtered to errors and warnings.
    public func openActivityLogErrors() {
        send(.selectActivityFilter(.errors))
        if !isActivitySidebarVisible {
            send(.toggleSidebar)
        }
    }

    public func dismissWarnings(signature: String) {
        dismissedWarningSignature = signature
    }

    public func toggleWorkspaceSwitcher() {
        isWorkspaceSwitcherPresented.toggle()
    }

    public func openInlineComposer(for card: FocusCardSnapshot, mode: InlineComposerMode) {
        let header = card.kind == .pullRequest
            ? "PR REVIEW · \(card.kindLabel)"
            : "COMMENT · \(card.kindLabel)"
        let resolvedMode: InlineComposerMode = card.kind == .pullRequest ? mode : .commentOnly
        if var existing = inlineComposer, existing.taskID == card.id {
            existing.mode = resolvedMode
            inlineComposer = existing
        } else {
            resetStaleActionStateIfNeeded(for: .inlineComposer)
            inlineComposer = InlineComposerState(
                taskID: card.id,
                headerTitle: header,
                isPR: card.kind == .pullRequest,
                mode: resolvedMode
            )
        }
    }

    public func closeInlineComposer() {
        guard !(activeActionOverlay == .inlineComposer && isSubmittingAction) else { return }
        inlineComposer = nil
        resetStaleActionStateIfNeeded(for: .inlineComposer)
    }

    public func openCloseReopenConfirmation(for card: FocusCardSnapshot) {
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

    public func closeCloseReopenConfirmation() {
        guard !(activeActionOverlay == .closeReopen && isSubmittingAction) else { return }
        closeReopenConfirmation = nil
        resetStaleActionStateIfNeeded(for: .closeReopen)
    }

    public func showUndoReopenToast(for taskID: TaskCanonicalID, label: String, duration: Duration = .seconds(5)) {
        undoReopenToast = UndoReopenToastState(taskID: taskID, message: "Closed \(label)")
        toastDismissTask?.cancel()
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.undoReopenToast = nil
        }
    }

    public func dismissUndoReopenToast() {
        toastDismissTask?.cancel()
        undoReopenToast = nil
    }

    public func openCopilotDelegation(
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
            availableRepositories: availableRepositories.isEmpty ? [defaultRepo].filter { !$0.isEmpty } : availableRepositories,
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

    public func closeCopilotDelegation() {
        guard !(activeActionOverlay == .copilotDelegation && isSubmittingAction) else { return }
        copilotDelegation = nil
        resetStaleActionStateIfNeeded(for: .copilotDelegation)
    }

    public func selectCopilotRepository(_ repoFullName: String) {
        guard var current = copilotDelegation else { return }
        let trimmed = repoFullName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current.targetRepository.caseInsensitiveCompare(trimmed) != .orderedSame else { return }
        current.targetRepository = trimmed
        current.customAgent = ""
        current.availableCustomAgents = []
        current.isConfirmed = false
        if !trimmed.isEmpty && !current.availableRepositories.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            current.availableRepositories.append(trimmed)
        }
        current.availability = trimmed.isEmpty ? .available : .checking
        copilotDelegation = current
        if !trimmed.isEmpty {
            probeCopilotCapability(for: trimmed)
        }
    }

    public func retryCopilotCapabilityCheck() {
        guard var current = copilotDelegation else { return }
        let repo = current.targetRepository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return }
        current.availability = .checking
        copilotDelegation = current
        probeCopilotCapability(for: repo)
    }

    public func applyCopilotRepositories(_ repositories: [String]) {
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

    public func applyCopilotCapability(_ capability: RepoCapability) {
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
            let settingsURL = URL(string: "https://github.com/\(capability.repoFullName)/settings/copilot/coding_agent")
                ?? URL(string: "https://github.com/\(capability.repoFullName)/settings")!
            current.availability = .unavailable(repoFullName: capability.repoFullName, settingsURL: settingsURL)
        }
        copilotDelegation = current
    }

    public func applyCopilotCapabilityError(repoFullName: String, message: String) {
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

    public func markDeviceCodeCopied() {
        didRecentlyCopyDeviceCode = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            self?.didRecentlyCopyDeviceCode = false
        }
    }

    public func toggleExpandedActivityEntry(_ id: UUID) {
        if expandedActivityEntryIDs.contains(id) {
            expandedActivityEntryIDs.remove(id)
        } else {
            expandedActivityEntryIDs.insert(id)
        }
    }

    public func markActivityLogCopied() {
        didRecentlyCopyActivityLog = true
        activityCopyResetTask?.cancel()
        activityCopyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            self?.didRecentlyCopyActivityLog = false
        }
    }

    public func send(_ intent: UIIntent) {
        switch intent {
        case .retryStartup:
            isRetryingStartup = true
        case .copyDeviceCode, .openDeviceVerificationPage:
            markDeviceCodeCopied()
        case .copyActivityLog:
            markActivityLogCopied()
        case .submitComment, .submitPRReview:
            activeActionOverlay = .inlineComposer
        case .confirmCloseOrReopen:
            activeActionOverlay = .closeReopen
        case .submitCopilotDelegation:
            activeActionOverlay = .copilotDelegation
        case .markNotificationRead:
            activeActionOverlay = .cardInlineAction
        case .snoozeFocusedTask, .unsnoozeTask, .unsnoozeAll, .signOut, .clearLocalCache, .clearActivityLog, .openExternalURL:
            activeActionOverlay = nil
        case .resetActionState:
            activeActionOverlay = nil
        default:
            break
        }
        dispatchHandler(intent)
    }
}
