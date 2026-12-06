import Foundation
public import Domain
public import GitHubAPI
public import Storage
public import AI

/// Background actor coordinating Auth, Workspace, Action, SyncScheduler, and Activity subsystems.
public actor AppContainer: AppCoreDriving {
    public typealias StateObserver = @Sendable (AppCoreSnapshot) async -> Void

    private let configuration: AppConfiguration
    private let authClient: any GitHubAuthProviding
    private let syncClient: any GitHubSyncProviding
    private let actionClient: any GitHubActionProviding
    private let cacheStore: any GitHubCacheStore
    private let userStateStore: any UserStateStore
    private let preferencesStore: any PreferencesStore
    private let activityLogStore: any ActivityLogStore
    private let tokenStore: any TokenStore
    private let urlOpener: any URLOpening
    private let clipboardCopier: any ClipboardCopying
    private let aiPipeline: any AIPipelineExecuting
    private var onStateChange: StateObserver

    private var currentState = AppCoreSnapshot()
    private var epoch: UInt64 = 0

    public init(
        configuration: AppConfiguration,
        authClient: any GitHubAuthProviding,
        syncClient: any GitHubSyncProviding,
        actionClient: any GitHubActionProviding,
        cacheStore: any GitHubCacheStore,
        userStateStore: any UserStateStore,
        preferencesStore: any PreferencesStore,
        activityLogStore: any ActivityLogStore,
        tokenStore: any TokenStore,
        urlOpener: any URLOpening,
        clipboardCopier: any ClipboardCopying,
        aiPipeline: any AIPipelineExecuting = DisabledAIPipeline(),
        onStateChange: @escaping StateObserver = { _ in }
    ) {
        self.configuration = configuration
        self.authClient = authClient
        self.syncClient = syncClient
        self.actionClient = actionClient
        self.cacheStore = cacheStore
        self.userStateStore = userStateStore
        self.preferencesStore = preferencesStore
        self.activityLogStore = activityLogStore
        self.tokenStore = tokenStore
        self.urlOpener = urlOpener
        self.clipboardCopier = clipboardCopier
        self.aiPipeline = aiPipeline
        self.onStateChange = onStateChange
    }

    public func setStateObserver(_ observer: @escaping StateObserver) {
        self.onStateChange = observer
    }

    public func snapshot() async -> AppCoreSnapshot {
        assertNotMainThread()
        return currentState
    }

    public func start() async {
        assertNotMainThread()
        let prefs = await preferencesStore.load()
        do {
            if let session = try await tokenStore.loadSession() {
                let personalScope = WorkspaceScope.personal(ownerLogin: session.user.login)
                let initialScope = prefs.lastWorkspaceScope ?? personalScope
                currentState = AppCoreSnapshot(
                    auth: .signedIn(session.user),
                    workspace: WorkspaceCoreState(
                        activeScope: initialScope,
                        workspaces: [WorkspaceSummary(scope: personalScope)],
                        loadState: .initial
                    ),
                    action: .idle,
                    activity: ActivityLogCoreState(isVisible: prefs.sidebarVisible)
                )
            } else {
                currentState = AppCoreSnapshot(
                    auth: .signedOut,
                    workspace: WorkspaceCoreState(),
                    action: .idle,
                    activity: ActivityLogCoreState(isVisible: prefs.sidebarVisible)
                )
            }
        } catch {
            currentState = AppCoreSnapshot(
                auth: .signedOut,
                workspace: WorkspaceCoreState(),
                action: .idle,
                activity: ActivityLogCoreState(isVisible: prefs.sidebarVisible)
            )
        }
        await publishState()
    }

    public func handle(_ intent: AppIntent) async {
        assertNotMainThread()
        switch intent {
        case .toggleSidebar:
            let nextVisible = !currentState.activity.isVisible
            _ = await preferencesStore.update { $0.sidebarVisible = nextVisible }
            let entries = (try? await activityLogStore.recentEntries(
                filter: currentState.activity.filter,
                limit: currentState.activity.maxEntries
            )) ?? []
            currentState = AppCoreSnapshot(
                auth: currentState.auth,
                workspace: currentState.workspace,
                action: currentState.action,
                activity: ActivityLogCoreState(
                    isVisible: nextVisible,
                    filter: currentState.activity.filter,
                    entries: entries,
                    maxEntries: currentState.activity.maxEntries
                )
            )
            await publishState()

        case .selectActivityFilter(let filter):
            let entries = (try? await activityLogStore.recentEntries(
                filter: filter,
                limit: currentState.activity.maxEntries
            )) ?? []
            currentState = AppCoreSnapshot(
                auth: currentState.auth,
                workspace: currentState.workspace,
                action: currentState.action,
                activity: ActivityLogCoreState(
                    isVisible: currentState.activity.isVisible,
                    filter: filter,
                    entries: entries,
                    maxEntries: currentState.activity.maxEntries
                )
            )
            await publishState()

        case .clearActivityLog:
            try? await activityLogStore.clearAll()
            currentState = AppCoreSnapshot(
                auth: currentState.auth,
                workspace: currentState.workspace,
                action: currentState.action,
                activity: ActivityLogCoreState(
                    isVisible: currentState.activity.isVisible,
                    filter: currentState.activity.filter,
                    entries: [],
                    maxEntries: currentState.activity.maxEntries
                )
            )
            await publishState()

        case .selectWorkspace(let scope):
            epoch &+= 1
            _ = await preferencesStore.update { $0.lastWorkspaceScope = scope }
            currentState = AppCoreSnapshot(
                auth: currentState.auth,
                workspace: WorkspaceCoreState(
                    activeScope: scope,
                    workspaces: currentState.workspace.workspaces,
                    loadState: .loading(statusMessage: "Fetching tasks for \(scope.displayTitle)...")
                ),
                action: currentState.action,
                activity: currentState.activity
            )
            await publishState()

        case .refreshWorkspace:
            guard let scope = currentState.workspace.activeScope else { return }
            epoch &+= 1
            currentState = AppCoreSnapshot(
                auth: currentState.auth,
                workspace: WorkspaceCoreState(
                    activeScope: scope,
                    workspaces: currentState.workspace.workspaces,
                    loadState: .success(
                        FocusQueueState(scope: scope, rankedTasks: [], snoozedCount: 0),
                        metadata: LoadMetadata(isRefreshing: false, lastUpdated: Date())
                    )
                ),
                action: currentState.action,
                activity: currentState.activity
            )
            await publishState()

        case .openExternalURL(let url):
            try? await urlOpener.openExternalURL(url)

        case .copyText(let text):
            await clipboardCopier.copyString(text)

        case .signOut:
            try? await tokenStore.clearSession()
            try? await cacheStore.purgeAllCachedData()
            currentState = AppCoreSnapshot(
                auth: .signedOut,
                workspace: WorkspaceCoreState(),
                action: .idle,
                activity: currentState.activity
            )
            await publishState()

        case .startDeviceSignIn, .cancelSignIn, .skipFocusedTask:
            await publishState()
        }
    }

    public func handleLifecycle(_ event: AppLifecycleEvent) async {
        assertNotMainThread()
        if event == .willTerminate {
            await shutdown()
        }
    }

    public func shutdown() async {
        assertNotMainThread()
    }

    private func publishState() async {
        await onStateChange(currentState)
    }
}
