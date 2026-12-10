import AI
package import Domain
import Foundation
package import GitHubAPI
package import Storage

/// Background actor coordinating Auth, Workspace, Action, SyncScheduler, and Activity subsystems.
package actor AppContainer: AppCoreDriving {
    package typealias StateObserver = @Sendable (AppCoreSnapshot) async -> Void

    let configuration: AppConfiguration
    let authCoordinator: AuthCoordinator
    let workspaceCoordinator: WorkspaceCoordinator
    let actionCoordinator: ActionCoordinator
    let activityCoordinator: ActivityCoordinator
    let eventStreamCoordinator: EventStreamCoordinator
    let syncScheduler: SyncScheduler
    let cacheStore: any GitHubCacheStore
    let userStateStore: any UserStateStore
    let preferencesStore: any PreferencesStore
    let activityLogStore: any ActivityLogStore
    let urlOpener: any URLOpening
    let clipboardCopier: any ClipboardCopying
    private let aiPipeline: any AIPipelineExecuting
    let now: AuthCoordinator.NowFunction
    var onStateChange: StateObserver

    var currentState = AppCoreSnapshot()
    var currentSignedInLogin: String?
    var lastClosedTask: TaskItem?
    var eventStreamTargetSyncTask: Task<Void, Never>?

    package init(
        configuration: AppConfiguration,
        authClient: any GitHubAuthProviding,
        syncClient: any GitHubSyncProviding,
        actionClient: any GitHubActionProviding,
        eventStreamClient: (any GitHubEventStreamProviding)? = nil,
        cacheStore: any GitHubCacheStore,
        validatorStore: any HTTPValidatorStore,
        blobStore: any ArtifactBlobStore,
        userStateStore: any UserStateStore,
        preferencesStore: any PreferencesStore,
        activityLogStore: any ActivityLogStore,
        tokenStore: any TokenStore,
        urlOpener: any URLOpening,
        clipboardCopier: any ClipboardCopying,
        prioritizer: any TaskPrioritizing = RuleBasedPrioritizer(),
        aiPipeline: any AIPipelineExecuting = DisabledAIPipeline(),
        sleep: @escaping AuthCoordinator.SleepFunction = { seconds in
            try await Task.sleep(for: .seconds(seconds))
        },
        now: @escaping AuthCoordinator.NowFunction = Date.init,
        onStateChange: @escaping StateObserver = { _ in }
    ) {
        self.configuration = configuration
        let authCoord = AuthCoordinator(
            authClient: authClient,
            tokenStore: tokenStore,
            cacheStore: cacheStore,
            validatorStore: validatorStore,
            blobStore: blobStore,
            activityLogStore: activityLogStore,
            urlOpener: urlOpener,
            clipboardCopier: clipboardCopier,
            sleep: sleep,
            now: now
        )
        self.authCoordinator = authCoord

        let activityCoord = ActivityCoordinator(
            activityLogStore: activityLogStore,
            preferencesStore: preferencesStore,
            clipboardCopier: clipboardCopier
        )
        self.activityCoordinator = activityCoord

        let workspaceCoord = WorkspaceCoordinator(
            syncClient: syncClient,
            cacheStore: cacheStore,
            validatorStore: validatorStore,
            userStateStore: userStateStore,
            preferencesStore: preferencesStore,
            prioritizer: prioritizer,
            onUnauthorized: { reason in
                await authCoord.handleUnauthorized(reason: reason)
            },
            onActivityEntry: { entry in
                await activityCoord.record(entry)
            },
            now: now
        )
        self.workspaceCoordinator = workspaceCoord

        self.actionCoordinator = ActionCoordinator(
            actionClient: actionClient,
            syncClient: syncClient,
            cacheStore: cacheStore,
            validatorStore: validatorStore,
            userStateStore: userStateStore,
            activityLogStore: activityLogStore,
            onPostActionAdvance: {
                await workspaceCoord.rerankLocally(trigger: .postAction)
            },
            onUnauthorized: { reason in
                await authCoord.handleUnauthorized(reason: reason)
            },
            onSSORequired: { scope in
                await workspaceCoord.updateWorkspaceSSOStatus(.ssoRequired, for: scope)
            },
            now: now
        )

        self.syncScheduler = SyncScheduler(
            preferencesStore: preferencesStore,
            onBackgroundRefresh: {
                await workspaceCoord.refresh(trigger: .background)
            },
            onSnoozeWake: {
                await workspaceCoord.rerankLocally(trigger: .postAction)
            },
            hasActiveCopilotSession: {
                await workspaceCoord.hasActiveCopilotSession()
            },
            earliestSnoozeWakeDate: {
                await workspaceCoord.earliestSnoozeWakeDate()
            },
            nextEligibleRefreshDate: {
                await workspaceCoord.nextEligibleBackgroundRefreshDate()
            },
            consecutiveSyncFailures: {
                await workspaceCoord.consecutiveSyncFailuresCount()
            },
            nextVolatileRefreshDate: {
                await workspaceCoord.nextVolatileRefreshDate()
            },
            onVolatileRefresh: {
                await workspaceCoord.refreshVolatile()
            },
            sleep: sleep,
            now: now
        )

        self.eventStreamCoordinator = EventStreamCoordinator(
            client: eventStreamClient,
            onPullRequestRefresh: { owner, repo, number, canonicalID, eventTypes in
                await workspaceCoord.refreshPullRequest(
                    owner: owner,
                    repo: repo,
                    number: number,
                    canonicalID: canonicalID,
                    eventTypes: eventTypes
                )
            },
            onUnauthorized: { reason in
                await authCoord.handleUnauthorized(reason: reason)
            },
            onActivityEntry: { entry in
                await activityCoord.record(entry)
            },
            sleep: sleep,
            now: now
        )

        self.cacheStore = cacheStore
        self.userStateStore = userStateStore
        self.preferencesStore = preferencesStore
        self.activityLogStore = activityLogStore
        self.urlOpener = urlOpener
        self.clipboardCopier = clipboardCopier
        self.aiPipeline = aiPipeline
        self.now = now
        self.onStateChange = onStateChange
    }

    package func setStateObserver(_ observer: @escaping StateObserver) {
        self.onStateChange = observer
    }

    package func snapshot() async -> AppCoreSnapshot {
        assertNotMainThread()
        return currentState
    }

    package func start() async {
        assertNotMainThread()
        await authCoordinator.setObserver { [weak self] outcome in
            await self?.applyAuthOutcome(outcome)
        }
        await authCoordinator.setBeforeSessionInvalidationHandler { [weak self] in
            await self?.cleanupStreamsBeforeSessionInvalidation()
        }
        await workspaceCoordinator.setObserver { [weak self] workspaceState in
            await self?.applyWorkspaceState(workspaceState)
        }
        await actionCoordinator.setObserver { [weak self] actionState in
            await self?.applyActionState(actionState)
        }
        await activityCoordinator.setObserver { [weak self] activityState in
            await self?.applyActivityState(activityState)
        }
        await eventStreamCoordinator.setObserver { [weak self] eventStreamsState in
            await self?.applyEventStreamsState(eventStreamsState)
        }
        await workspaceCoordinator.setFocusPinProvider { [weak self] in
            await self?.isActionFocusPinned() ?? false
        }
        let streams = eventStreamCoordinator
        await workspaceCoordinator.setStreamedTasksProvider {
            await streams.connectedTaskIDs()
        }
        let prefs = await preferencesStore.load()
        currentState.action = .idle
        currentState.activity = ActivityLogCoreState(isVisible: prefs.sidebarVisible)
        currentState.eventStreams = await eventStreamCoordinator.currentState()
        currentState.preferences = prefs
        _ = await activityCoordinator.bootstrap(isVisible: prefs.sidebarVisible)
        _ = await authCoordinator.bootstrap()
    }

    package func recordAPITrace(_ trace: APITraceEvent) async {
        assertNotMainThread()
        await activityCoordinator.recordAPITrace(trace)
    }

    package func handleUnauthorized(reason: AuthFailureReason = .tokenExpiredOrRevoked) async {
        assertNotMainThread()
        await authCoordinator.handleUnauthorized(reason: reason)
    }

    package func waitForAuthPolling() async {
        await authCoordinator.waitForPollingCompletion()
    }

    package func waitForWorkspaceSync() async {
        await workspaceCoordinator.waitForActiveSync()
    }

    package func prepareCopilotDelegation(owner: String, repo: String) async throws -> RepoCapability {
        assertNotMainThread()
        return try await actionCoordinator.prepareCopilotDelegation(owner: owner, repo: repo)
    }

    package func preparePullRequestMerge(owner: String, repo: String, number: Int) async throws
        -> PullRequestMergeOptions
    {
        assertNotMainThread()
        return try await actionCoordinator.preparePullRequestMerge(owner: owner, repo: repo, number: number)
    }

    package func loadWorkspaceRepositories() async -> [String] {
        assertNotMainThread()
        guard let scope = currentState.workspace.activeScope else { return [] }
        let taskRepos: [String]
        if case .success(let queue, _) = currentState.workspace.loadState {
            taskRepos = queue.rankedTasks.map { "\($0.item.repoOwner)/\($0.item.repoName)" }
        } else {
            taskRepos = []
        }
        return await actionCoordinator.loadWorkspaceRepositories(scope: scope, fallbackRepositories: taskRepos)
    }

    package func handleLifecycle(_ event: AppLifecycleEvent) async {
        assertNotMainThread()
        if event == .willTerminate {
            await shutdown()
            return
        }
        if case .networkChanged(true) = event {
            await workspaceCoordinator.resetTransientSyncBackoff()
        }
        await syncScheduler.handleLifecycle(event)
        await eventStreamCoordinator.handleLifecycle(event)
    }

    package func shutdown() async {
        assertNotMainThread()
        eventStreamTargetSyncTask?.cancel()
        eventStreamTargetSyncTask = nil
        await syncScheduler.stop()
        await eventStreamCoordinator.shutdownAndCleanup()
        await workspaceCoordinator.cancelAllWork()
    }

    package func handle(_ intent: AppIntent) async {
        assertNotMainThread()
        switch intent {
        case .startDeviceSignIn, .signInWithToken, .cancelSignIn, .copyDeviceCode, .openDeviceVerificationPage,
            .signOut:
            await handleAuthIntent(intent)
        case .toggleSidebar, .selectActivityFilter, .copyActivityLog, .clearActivityLog:
            await handleActivityIntent(intent)
        case .selectWorkspace,
            .refreshWorkspace,
            .skipFocusedTask,
            .unskipAllTasks,
            .updateRankingPolicy,
            .updatePreferences,
            .clearLocalCache:
            await handleWorkspaceIntent(intent)
        case .submitComment,
            .submitPRReview,
            .closeOrReopenTask,
            .mergePullRequest,
            .approveWorkflows,
            .undoCloseReopen,
            .markNotificationDone,
            .assignIssueToCopilot,
            .startStandaloneCopilotTask,
            .snoozeTask,
            .unsnoozeTask,
            .unsnoozeAll,
            .resetActionState,
            .rejectInvalidRequest:
            await handleTaskActionIntent(intent)
        case .openExternalURL, .copyText:
            await handleSystemIntent(intent)
        }
    }
}
