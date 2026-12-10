package import Domain
package import Foundation
package import Storage

package struct WorkspaceErrorDisplay: Equatable, Sendable {
    package let title: String
    package let message: String

    package init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

package struct FocusedTaskDetailCore: Equatable, Sendable {
    package let taskID: TaskCanonicalID
    package let headRefName: String?
    package let baseRefName: String?
    package let failingCheckNames: [String]
    /// Fresh REST merge state for the focused PR (work searches leave most PRs unresolved).
    package let mergeableState: SignalAvailability<MergeableState>?
    package let latestCommentAuthor: String?
    package let latestCommentBody: String?
    package let latestCommentUpdatedAt: Date?
    package let bodyMarkdown: String?
    package let authorLogin: String?
    package let authorAvatarData: Data?
    package let initiatorRole: TaskInitiatorRole?
    package let initiatorLogin: String?
    package let initiatorAvatarData: Data?

    package init(
        taskID: TaskCanonicalID,
        headRefName: String? = nil,
        baseRefName: String? = nil,
        failingCheckNames: [String] = [],
        mergeableState: SignalAvailability<MergeableState>? = nil,
        latestCommentAuthor: String? = nil,
        latestCommentBody: String? = nil,
        latestCommentUpdatedAt: Date? = nil,
        bodyMarkdown: String? = nil,
        authorLogin: String? = nil,
        authorAvatarData: Data? = nil,
        initiatorRole: TaskInitiatorRole? = nil,
        initiatorLogin: String? = nil,
        initiatorAvatarData: Data? = nil
    ) {
        self.taskID = taskID
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.failingCheckNames = failingCheckNames
        self.mergeableState = mergeableState
        self.latestCommentAuthor = latestCommentAuthor
        self.latestCommentBody = latestCommentBody
        self.latestCommentUpdatedAt = latestCommentUpdatedAt
        self.bodyMarkdown = bodyMarkdown
        self.authorLogin = authorLogin
        self.authorAvatarData = authorAvatarData
        self.initiatorRole = initiatorRole
        self.initiatorLogin = initiatorLogin
        self.initiatorAvatarData = initiatorAvatarData
    }
}

package struct FocusQueueState: Equatable, Sendable {
    package let scope: WorkspaceScope
    package let rankedTasks: [RankedTask]
    package let snoozedCount: Int
    package let skippedCount: Int

    package var focusedTask: RankedTask? { rankedTasks.first }
    package var nextUpTask: RankedTask? { rankedTasks.dropFirst().first }

    package init(
        scope: WorkspaceScope,
        rankedTasks: [RankedTask] = [],
        snoozedCount: Int = 0,
        skippedCount: Int = 0
    ) {
        self.scope = scope
        self.rankedTasks = rankedTasks
        self.snoozedCount = snoozedCount
        self.skippedCount = skippedCount
    }
}

package struct WorkspaceCoreState: Equatable, Sendable {
    package let activeScope: WorkspaceScope?
    package let workspaces: [WorkspaceSummary]
    package let loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>
    package let focusedDetail: FocusedTaskDetailCore?

    package init(
        activeScope: WorkspaceScope? = nil,
        workspaces: [WorkspaceSummary] = [],
        loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay> = .initial,
        focusedDetail: FocusedTaskDetailCore? = nil
    ) {
        self.activeScope = activeScope
        self.workspaces = workspaces
        self.loadState = loadState
        self.focusedDetail = focusedDetail
    }
}

package struct ActivityLogCoreState: Equatable, Sendable {
    package let isVisible: Bool
    package let filter: ActivityFilter
    package let entries: [ActivityEntry]
    package let totalEntryCount: Int
    package let warningOrErrorCount: Int
    package let maxEntries: Int

    package init(
        isVisible: Bool = false,
        filter: ActivityFilter = .all,
        entries: [ActivityEntry] = [],
        totalEntryCount: Int? = nil,
        warningOrErrorCount: Int = 0,
        maxEntries: Int = 500
    ) {
        self.isVisible = isVisible
        self.filter = filter
        self.entries = entries
        self.totalEntryCount = totalEntryCount ?? entries.count
        self.warningOrErrorCount = warningOrErrorCount
        self.maxEntries = maxEntries
    }
}

package struct EventStreamsCoreState: Equatable, Sendable {
    package let availability: EventStreamAvailability
    package let maxConcurrentStreams: Int
    package let streams: [ActiveEventStream]
    package let pauseReason: EventStreamPauseReason?
    package let limitReached: Bool

    package var overallStatus: EventStreamOverallStatus {
        EventStreamOverallStatus.resolve(
            availability: availability,
            pauseReason: pauseReason,
            limitReached: limitReached,
            streams: streams
        )
    }

    package init(
        availability: EventStreamAvailability = .unknown,
        maxConcurrentStreams: Int = 5,
        streams: [ActiveEventStream] = [],
        pauseReason: EventStreamPauseReason? = nil,
        limitReached: Bool = false
    ) {
        self.availability = availability
        self.maxConcurrentStreams = maxConcurrentStreams
        self.streams = streams
        self.pauseReason = pauseReason
        self.limitReached = limitReached
    }
}

package struct AppCoreSnapshot: Equatable, Sendable {
    package var auth: AuthState
    package var workspace: WorkspaceCoreState
    package var action: ActionState
    package var activity: ActivityLogCoreState
    package var eventStreams: EventStreamsCoreState
    package var preferences: AppPreferences
    package var snoozedTasks: [SnoozedTask]

    package init(
        auth: AuthState = .unknown,
        workspace: WorkspaceCoreState = WorkspaceCoreState(),
        action: ActionState = .idle,
        activity: ActivityLogCoreState = ActivityLogCoreState(),
        eventStreams: EventStreamsCoreState = EventStreamsCoreState(),
        preferences: AppPreferences = .default,
        snoozedTasks: [SnoozedTask] = []
    ) {
        self.auth = auth
        self.workspace = workspace
        self.action = action
        self.activity = activity
        self.eventStreams = eventStreams
        self.preferences = preferences
        self.snoozedTasks = snoozedTasks
    }
}

package protocol AppCoreDriving: Sendable {
    func snapshot() async -> AppCoreSnapshot
    func start() async
    func handle(_ intent: AppIntent) async
    func handleLifecycle(_ event: AppLifecycleEvent) async
    func shutdown() async
}
