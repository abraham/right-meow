public import Domain

public struct WorkspaceErrorDisplay: Equatable, Sendable {
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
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

    public init(
        activeScope: WorkspaceScope? = nil,
        workspaces: [WorkspaceSummary] = [],
        loadState: AsyncState<FocusQueueState, WorkspaceErrorDisplay> = .initial
    ) {
        self.activeScope = activeScope
        self.workspaces = workspaces
        self.loadState = loadState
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

    public init(
        auth: AuthState = .unknown,
        workspace: WorkspaceCoreState = WorkspaceCoreState(),
        action: ActionState = .idle,
        activity: ActivityLogCoreState = ActivityLogCoreState(),
        preferences: AppPreferences = .default
    ) {
        self.auth = auth
        self.workspace = workspace
        self.action = action
        self.activity = activity
        self.preferences = preferences
    }
}

public protocol AppCoreDriving: Sendable {
    func snapshot() async -> AppCoreSnapshot
    func start() async
    func handle(_ intent: AppIntent) async
    func handleLifecycle(_ event: AppLifecycleEvent) async
    func shutdown() async
}
