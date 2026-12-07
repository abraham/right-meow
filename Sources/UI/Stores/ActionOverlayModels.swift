package import Domain
package import Foundation

package enum InlineComposerMode: String, CaseIterable, Equatable, Sendable {
    case commentOnly = "Comment Only"
    case approve = "Approve"
    case requestChanges = "Request Changes"

    /// Review event submitted when this mode is used on a pull request.
    package var reviewEvent: ReviewEvent {
        switch self {
        case .commentOnly: .comment
        case .approve: .approve
        case .requestChanges: .requestChanges
        }
    }
}

package enum CloseReasonOption: String, CaseIterable, Equatable, Sendable {
    case completed = "Completed"
    case notPlanned = "Not planned"

    package var issueStateReason: IssueStateReason {
        switch self {
        case .completed: .completed
        case .notPlanned: .notPlanned
        }
    }
}

package struct InlineComposerState: Equatable, Sendable {
    package let taskID: TaskCanonicalID
    package let headerTitle: String
    package let isPR: Bool
    package var mode: InlineComposerMode
    package var draftText: String

    package init(
        taskID: TaskCanonicalID,
        headerTitle: String,
        isPR: Bool,
        mode: InlineComposerMode,
        draftText: String = ""
    ) {
        self.taskID = taskID
        self.headerTitle = headerTitle
        self.isPR = isPR
        self.mode = mode
        self.draftText = draftText
    }

    package var canSubmit: Bool {
        if mode == .approve {
            return true
        }
        return !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

extension MergeMethod {
    /// Picker label, matching GitHub's merge button wording.
    package var displayName: String {
        switch self {
        case .merge: "Create a merge commit"
        case .squash: "Squash and merge"
        case .rebase: "Rebase and merge"
        }
    }

    package var confirmButtonTitle: String {
        switch self {
        case .merge: "Merge PR"
        case .squash: "Squash and Merge"
        case .rebase: "Rebase and Merge"
        }
    }
}

package enum MergeOptionsAvailability: Equatable, Sendable {
    case loading
    case ready(PullRequestMergeOptions)
    case failed(message: String)
}

/// Merge confirmation sheet. Options (allowed methods, the viewer's default, head commit) load when it opens.
package struct MergeConfirmationState: Equatable, Sendable {
    package let taskID: TaskCanonicalID
    package let number: Int
    package let title: String
    package let repositoryFullName: String
    package var availability: MergeOptionsAvailability
    package var selectedMethod: MergeMethod?

    package init(
        taskID: TaskCanonicalID,
        number: Int,
        title: String,
        repositoryFullName: String,
        availability: MergeOptionsAvailability = .loading,
        selectedMethod: MergeMethod? = nil
    ) {
        self.taskID = taskID
        self.number = number
        self.title = title
        self.repositoryFullName = repositoryFullName
        self.availability = availability
        self.selectedMethod = selectedMethod
    }

    package var heading: String { "Merge PR #\(number)?" }

    package var allowedMethods: [MergeMethod] {
        if case .ready(let options) = availability {
            return options.allowedMethods
        }
        return []
    }

    /// The intent to send on confirm, or `nil` until options have loaded and a method is chosen.
    package var confirmIntent: UIIntent? {
        guard case .ready(let options) = availability, let method = selectedMethod else { return nil }
        return .confirmMerge(taskID: taskID, method: method, expectedHeadSHA: options.headSHA)
    }
}

package struct CloseReopenConfirmationState: Equatable, Sendable {
    package let taskID: TaskCanonicalID
    package let kind: TaskKind
    package let number: Int?
    package let title: String
    package let repositoryFullName: String
    package let isClosing: Bool
    package var issueCloseReason: CloseReasonOption

    package init(
        taskID: TaskCanonicalID,
        kind: TaskKind,
        number: Int?,
        title: String,
        repositoryFullName: String,
        isClosing: Bool,
        issueCloseReason: CloseReasonOption = .completed
    ) {
        self.taskID = taskID
        self.kind = kind
        self.number = number
        self.title = title
        self.repositoryFullName = repositoryFullName
        self.isClosing = isClosing
        self.issueCloseReason = issueCloseReason
    }

    package var actionVerb: String { isClosing ? "Close" : "Reopen" }
    package var entityWord: String { kind == .pullRequest ? "PR" : "Issue" }
    package var heading: String {
        let numText = number.map { " #\($0)" } ?? ""
        return "\(actionVerb) \(entityWord)\(numText)?"
    }
    package var confirmButtonTitle: String { "\(actionVerb) \(entityWord)" }
}

package struct UndoReopenToastState: Equatable, Sendable {
    package let taskID: TaskCanonicalID
    package let message: String

    package init(taskID: TaskCanonicalID, message: String) {
        self.taskID = taskID
        self.message = message
    }
}

package enum CopilotDelegationMode: Equatable, Hashable, Sendable {
    case assignIssue(issueNumber: Int)
    case standaloneTask
}

package enum CopilotDelegationAvailability: Equatable, Sendable {
    case checking
    case available
    case unavailable(repoFullName: String, settingsURL: URL)
    case failed(repoFullName: String, message: String)
}

package struct CopilotDelegationSubmission: Equatable, Sendable {
    package let taskID: TaskCanonicalID?
    package let mode: CopilotDelegationMode
    package let targetRepository: String
    package let baseBranch: String
    package let model: String?
    package let customAgent: String?
    package let instructionsOrPrompt: String

    package init(
        taskID: TaskCanonicalID?,
        mode: CopilotDelegationMode,
        targetRepository: String,
        baseBranch: String,
        model: String?,
        customAgent: String?,
        instructionsOrPrompt: String
    ) {
        self.taskID = taskID
        self.mode = mode
        self.targetRepository = targetRepository
        self.baseBranch = baseBranch
        self.model = model
        self.customAgent = customAgent
        self.instructionsOrPrompt = instructionsOrPrompt
    }
}

package struct CopilotDelegationSheetState: Equatable, Sendable {
    package static let curatedModels: [String] = [
        "",  // Auto (default)
        "claude-sonnet-4.6",
        "claude-opus-4.6",
        "gpt-5.4",
        "gpt-5.3-codex",
    ]

    package let taskID: TaskCanonicalID?
    package let issueNumber: Int?
    package var mode: CopilotDelegationMode
    package var targetRepository: String
    package var availableRepositories: [String]
    package var baseBranch: String
    package var availableBranches: [String]
    package var selectedModel: String
    package var customAgent: String
    package var availableCustomAgents: [String]
    package var instructionsOrPrompt: String
    package var isConfirmed: Bool
    package var availability: CopilotDelegationAvailability
    package var isLoadingRepositories: Bool

    package init(
        taskID: TaskCanonicalID? = nil,
        issueNumber: Int? = nil,
        mode: CopilotDelegationMode = .standaloneTask,
        targetRepository: String,
        availableRepositories: [String] = [],
        baseBranch: String = "main",
        availableBranches: [String] = ["main"],
        selectedModel: String = "",
        customAgent: String = "",
        availableCustomAgents: [String] = [],
        instructionsOrPrompt: String = "",
        isConfirmed: Bool = false,
        availability: CopilotDelegationAvailability = .available,
        isLoadingRepositories: Bool = false
    ) {
        self.taskID = taskID
        self.issueNumber = issueNumber
        self.mode = mode
        self.targetRepository = targetRepository
        self.availableRepositories =
            availableRepositories.isEmpty ? [targetRepository].filter { !$0.isEmpty } : availableRepositories
        self.baseBranch = baseBranch
        self.availableBranches = availableBranches.isEmpty ? [baseBranch] : availableBranches
        self.selectedModel = selectedModel
        self.customAgent = customAgent
        self.availableCustomAgents = availableCustomAgents
        self.instructionsOrPrompt = instructionsOrPrompt
        self.isConfirmed = isConfirmed
        self.availability = availability
        self.isLoadingRepositories = isLoadingRepositories
    }

    package var hasValidRepositoryFormat: Bool {
        let parts =
            targetRepository
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", maxSplits: 1)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
    }

    package var canSubmit: Bool {
        guard availability == .available, isConfirmed else { return false }
        guard hasValidRepositoryFormat else { return false }
        switch mode {
        case .assignIssue:
            return true
        case .standaloneTask:
            return !instructionsOrPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    package func makeSubmission() -> CopilotDelegationSubmission {
        let cleanedModel = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedAgent = customAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        return CopilotDelegationSubmission(
            taskID: taskID,
            mode: mode,
            targetRepository: targetRepository.trimmingCharacters(in: .whitespacesAndNewlines),
            baseBranch: baseBranch.trimmingCharacters(in: .whitespacesAndNewlines),
            model: cleanedModel.isEmpty ? nil : cleanedModel,
            customAgent: cleanedAgent.isEmpty ? nil : cleanedAgent,
            instructionsOrPrompt: instructionsOrPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

package enum SnoozePreset: String, CaseIterable, Equatable, Sendable {
    case oneHour
    case laterToday
    case tomorrowMorning
    case nextWeek

    package var title: String {
        switch self {
        case .oneHour: "Snooze for 1 hour"
        case .laterToday: "Later today (4:00 PM)"
        case .tomorrowMorning: "Tomorrow morning (9:00 AM)"
        case .nextWeek: "Next week (Mon 9:00 AM)"
        }
    }

    package func targetDate(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .oneHour:
            return now.addingTimeInterval(3_600)
        case .laterToday:
            var comps = calendar.dateComponents([.year, .month, .day], from: now)
            comps.hour = 16
            comps.minute = 0
            if let todayAt4 = calendar.date(from: comps), todayAt4 > now.addingTimeInterval(600) {
                return todayAt4
            }
            return now.addingTimeInterval(3 * 3_600)
        case .tomorrowMorning:
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
            var comps = calendar.dateComponents([.year, .month, .day], from: tomorrow)
            comps.hour = 9
            comps.minute = 0
            return calendar.date(from: comps) ?? tomorrow
        case .nextWeek:
            let nextMonday = calendar.nextDate(
                after: now,
                matching: DateComponents(hour: 9, minute: 0, weekday: 2),
                matchingPolicy: .nextTime
            )
            return nextMonday ?? now.addingTimeInterval(7 * 86_400)
        }
    }
}

package struct SnoozedItemDisplay: Identifiable, Equatable, Sendable {
    package let id: TaskCanonicalID
    package let title: String
    package let scopeTitle: String
    package let remainingText: String

    package init(id: TaskCanonicalID, title: String, scopeTitle: String, remainingText: String) {
        self.id = id
        self.title = title
        self.scopeTitle = scopeTitle
        self.remainingText = remainingText
    }
}
