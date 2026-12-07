public import Foundation
public import Domain

public enum InlineComposerMode: String, CaseIterable, Equatable, Sendable {
    case commentOnly = "Comment Only"
    case approve = "Approve"
    case requestChanges = "Request Changes"

    /// Review event submitted when this mode is used on a pull request.
    public var reviewEvent: ReviewEvent {
        switch self {
        case .commentOnly: .comment
        case .approve: .approve
        case .requestChanges: .requestChanges
        }
    }
}

public enum CloseReasonOption: String, CaseIterable, Equatable, Sendable {
    case completed = "Completed"
    case notPlanned = "Not planned"

    public var issueStateReason: IssueStateReason {
        switch self {
        case .completed: .completed
        case .notPlanned: .notPlanned
        }
    }
}

public struct InlineComposerState: Equatable, Sendable {
    public let taskID: TaskCanonicalID
    public let headerTitle: String
    public let isPR: Bool
    public var mode: InlineComposerMode
    public var draftText: String

    public init(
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

    public var canSubmit: Bool {
        if mode == .approve {
            return true
        }
        return !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct CloseReopenConfirmationState: Equatable, Sendable {
    public let taskID: TaskCanonicalID
    public let kind: TaskKind
    public let number: Int?
    public let title: String
    public let repositoryFullName: String
    public let isClosing: Bool
    public var issueCloseReason: CloseReasonOption

    public init(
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

    public var actionVerb: String { isClosing ? "Close" : "Reopen" }
    public var entityWord: String { kind == .pullRequest ? "PR" : "Issue" }
    public var heading: String {
        let numText = number.map { " #\($0)" } ?? ""
        return "\(actionVerb) \(entityWord)\(numText)?"
    }
    public var confirmButtonTitle: String { "\(actionVerb) \(entityWord)" }
}

public struct UndoReopenToastState: Equatable, Sendable {
    public let taskID: TaskCanonicalID
    public let message: String

    public init(taskID: TaskCanonicalID, message: String) {
        self.taskID = taskID
        self.message = message
    }
}

public enum CopilotDelegationMode: Equatable, Hashable, Sendable {
    case assignIssue(issueNumber: Int)
    case standaloneTask
}

public enum CopilotDelegationAvailability: Equatable, Sendable {
    case checking
    case available
    case unavailable(repoFullName: String, settingsURL: URL)
    case failed(repoFullName: String, message: String)
}

public struct CopilotDelegationSubmission: Equatable, Sendable {
    public let taskID: TaskCanonicalID?
    public let mode: CopilotDelegationMode
    public let targetRepository: String
    public let baseBranch: String
    public let model: String?
    public let customAgent: String?
    public let instructionsOrPrompt: String

    public init(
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

public struct CopilotDelegationSheetState: Equatable, Sendable {
    public static let curatedModels: [String] = [
        "", // Auto (default)
        "claude-sonnet-4.6",
        "claude-opus-4.6",
        "gpt-5.4",
        "gpt-5.3-codex",
    ]

    public let taskID: TaskCanonicalID?
    public let issueNumber: Int?
    public var mode: CopilotDelegationMode
    public var targetRepository: String
    public var availableRepositories: [String]
    public var baseBranch: String
    public var availableBranches: [String]
    public var selectedModel: String
    public var customAgent: String
    public var availableCustomAgents: [String]
    public var instructionsOrPrompt: String
    public var isConfirmed: Bool
    public var availability: CopilotDelegationAvailability
    public var isLoadingRepositories: Bool

    public init(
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
        self.availableRepositories = availableRepositories.isEmpty ? [targetRepository].filter { !$0.isEmpty } : availableRepositories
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

    public var hasValidRepositoryFormat: Bool {
        let parts = targetRepository
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", maxSplits: 1)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
    }

    public var canSubmit: Bool {
        guard availability == .available, isConfirmed else { return false }
        guard hasValidRepositoryFormat else { return false }
        switch mode {
        case .assignIssue:
            return true
        case .standaloneTask:
            return !instructionsOrPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public func makeSubmission() -> CopilotDelegationSubmission {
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

public enum SnoozePreset: String, CaseIterable, Equatable, Sendable {
    case oneHour
    case laterToday
    case tomorrowMorning
    case nextWeek

    public var title: String {
        switch self {
        case .oneHour: "Snooze for 1 hour"
        case .laterToday: "Later today (4:00 PM)"
        case .tomorrowMorning: "Tomorrow morning (9:00 AM)"
        case .nextWeek: "Next week (Mon 9:00 AM)"
        }
    }

    public func targetDate(from now: Date, calendar: Calendar = .current) -> Date {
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

public struct SnoozedItemDisplay: Identifiable, Equatable, Sendable {
    public let id: TaskCanonicalID
    public let title: String
    public let scopeTitle: String
    public let remainingText: String

    public init(id: TaskCanonicalID, title: String, scopeTitle: String, remainingText: String) {
        self.id = id
        self.title = title
        self.scopeTitle = scopeTitle
        self.remainingText = remainingText
    }
}
