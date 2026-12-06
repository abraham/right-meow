public import Foundation
public import Observation
public import Domain

public enum UIIntent: Equatable, Sendable {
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
    case submitCopilotDelegation(CopilotDelegationSubmission)
    case snoozeFocusedTask(taskID: TaskCanonicalID, until: Date)
    case unsnoozeTask(TaskCanonicalID)
}

/// Thin @MainActor store holding only immutable pre-formatted snapshots and lightweight UI overlay state.
@MainActor
@Observable
public final class AppUIStore {
    public private(set) var snapshot: AppDisplaySnapshot = .initial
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

    public func commit(_ newSnapshot: AppDisplaySnapshot) {
        guard snapshot != newSnapshot else { return }
        snapshot = newSnapshot

        // Preserve inline composer draft on `.failed`; dismiss composer on `.succeeded`.
        if case .succeeded = newSnapshot.actionState {
            inlineComposer = nil
            closeReopenConfirmation = nil
            copilotDelegation = nil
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
            inlineComposer = InlineComposerState(
                taskID: card.id,
                headerTitle: header,
                isPR: card.kind == .pullRequest,
                mode: resolvedMode
            )
        }
    }

    public func closeInlineComposer() {
        inlineComposer = nil
    }

    public func openCloseReopenConfirmation(for card: FocusCardSnapshot) {
        closeReopenConfirmation = CloseReopenConfirmationState(
            taskID: card.id,
            kind: card.kind,
            number: card.number,
            title: card.title,
            repositoryFullName: card.repositoryFullName,
            isClosing: card.isOpen
        )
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
        let defaultRepo = card?.repositoryFullName ?? availableRepositories.first ?? ""
        let issueNumber = (card?.kind == .issue) ? card?.number : nil
        let mode: CopilotDelegationMode = issueNumber.map { .assignIssue(issueNumber: $0) } ?? .standaloneTask
        copilotDelegation = CopilotDelegationSheetState(
            taskID: card?.id,
            issueNumber: issueNumber,
            mode: mode,
            targetRepository: defaultRepo,
            availableRepositories: availableRepositories.isEmpty ? [defaultRepo].filter { !$0.isEmpty } : availableRepositories,
            baseBranch: availableBranches.first ?? "main",
            availableBranches: availableBranches,
            availableCustomAgents: availableCustomAgents,
            availability: defaultRepo.isEmpty ? .available : availability
        )

        if availability == .checking, !defaultRepo.isEmpty {
            let parts = defaultRepo.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                send(.prepareCopilotDelegation(owner: parts[0], repo: parts[1]))
            }
        }
    }

    public func applyCopilotCapability(_ capability: RepoCapability) {
        guard var current = copilotDelegation else { return }
        guard current.targetRepository.caseInsensitiveCompare(capability.repoFullName) == .orderedSame else {
            return
        }
        if capability.copilotAvailable {
            current.availability = .available
            let defaultBranch = capability.defaultBranch ?? "main"
            current.baseBranch = defaultBranch
            if !current.availableBranches.contains(defaultBranch) {
                current.availableBranches = [defaultBranch] + current.availableBranches
            }
            current.availableCustomAgents = capability.customAgents
        } else {
            let settingsURL = URL(string: "https://github.com/\(capability.repoFullName)/settings/copilot/coding_agent")
                ?? URL(string: "https://github.com/\(capability.repoFullName)/settings")!
            current.availability = .unavailable(repoFullName: capability.repoFullName, settingsURL: settingsURL)
        }
        copilotDelegation = current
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
        if case .copyDeviceCode = intent {
            markDeviceCodeCopied()
        } else if case .openDeviceVerificationPage = intent {
            markDeviceCodeCopied()
        } else if case .copyActivityLog = intent {
            markActivityLogCopied()
        }
        dispatchHandler(intent)
    }
}
