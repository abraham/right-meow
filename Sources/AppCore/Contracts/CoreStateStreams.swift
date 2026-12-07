public import Foundation
public import Domain
public import Storage

public struct WorkspaceErrorDisplay: Equatable, Sendable {
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

public struct FocusedTaskDetailCore: Equatable, Sendable {
    public let taskID: TaskCanonicalID
    public let headRefName: String?
    public let baseRefName: String?
    public let failingCheckNames: [String]
    public let latestCommentAuthor: String?
    public let latestCommentBody: String?
    public let latestCommentUpdatedAt: Date?
    public let bodyMarkdown: String?

    public init(
        taskID: TaskCanonicalID,
        headRefName: String? = nil,
        baseRefName: String? = nil,
        failingCheckNames: [String] = [],
        latestCommentAuthor: String? = nil,
        latestCommentBody: String? = nil,
        latestCommentUpdatedAt: Date? = nil,
        bodyMarkdown: String? = nil
    ) {
        self.taskID = taskID
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.failingCheckNames = failingCheckNames
        self.latestCommentAuthor = latestCommentAuthor
        self.latestCommentBody = latestCommentBody
        self.latestCommentUpdatedAt = latestCommentUpdatedAt
        self.bodyMarkdown = bodyMarkdown
    }
}

public struct FocusQueueState: Equatable, Sendable {
    public let scope: WorkspaceScope
    public let rankedTasks: [RankedTask]
    public let snoozedCount: Int

    public var focusedTask: RankedTask? { rankedTasks.first }
    public var nextUpTask: RankedTask? { rankedTasks.dropFirst().first }

    public init(scope: WorkspaceScope, rankedTasks: [RankedTask] = [], snoozedCount: Int = 0) {
        self.scope = scope
        self.rankedTasks = rankedTasks
        self.snoozedCount = snoozedCount
    }
}

public struct WorkspaceCoreState: Equatable, Sendable {
    public let activeScope: WorkspaceScope?
    public let workspaces: [WorkspaceSummary]
    public let loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay>
    public let focusedDetail: FocusedTaskDetailCore?

    public init(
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

public struct ActivityLogCoreState: Equatable, Sendable {
    public let isVisible: Bool
    public let filter: ActivityFilter
    public let entries: [ActivityEntry]
    public let totalEntryCount: Int
    public let warningOrErrorCount: Int
    public let maxEntries: Int

    public init(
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

public struct AppCoreSnapshot: Equatable, Sendable {
    public let auth: AuthState
    public let workspace: WorkspaceCoreState
    public let action: ActionState
    public let activity: ActivityLogCoreState
    public let preferences: AppPreferences
    public let snoozedTasks: [SnoozedTask]

    public init(
        auth: AuthState = .unknown,
        workspace: WorkspaceCoreState = WorkspaceCoreState(),
        action: ActionState = .idle,
        activity: ActivityLogCoreState = ActivityLogCoreState(),
        preferences: AppPreferences = .default,
        snoozedTasks: [SnoozedTask] = []
    ) {
        self.auth = auth
        self.workspace = workspace
        self.action = action
        self.activity = activity
        self.preferences = preferences
        self.snoozedTasks = snoozedTasks
    }
}

public protocol AppCoreDriving: Sendable {
    func snapshot() async -> AppCoreSnapshot
    func start() async
    func handle(_ intent: AppIntent) async
    func handleLifecycle(_ event: AppLifecycleEvent) async
    func shutdown() async
}
