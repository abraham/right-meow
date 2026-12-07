public import Foundation
public import Domain
public import GitHubAPI
public import Storage
public import AI

/// Background actor coordinating Auth, Workspace, Action, SyncScheduler, and Activity subsystems.
public actor AppContainer: AppCoreDriving {
    public typealias StateObserver = @Sendable (AppCoreSnapshot) async -> Void

    private let configuration: AppConfiguration
    private let authCoordinator: AuthCoordinator
    private let workspaceCoordinator: WorkspaceCoordinator
    private let actionCoordinator: ActionCoordinator
    private let activityCoordinator: ActivityCoordinator
    private let syncScheduler: SyncScheduler
    private let cacheStore: any GitHubCacheStore
    private let userStateStore: any UserStateStore
    private let preferencesStore: any PreferencesStore
    private let activityLogStore: any ActivityLogStore
    private let urlOpener: any URLOpening
    private let clipboardCopier: any ClipboardCopying
    private let aiPipeline: any AIPipelineExecuting
    private let now: AuthCoordinator.NowFunction
    private var onStateChange: StateObserver

    private var currentState = AppCoreSnapshot()
    private var currentSignedInLogin: String?
    private var lastClosedTask: TaskItem?

    public init(
        configuration: AppConfiguration,
        authClient: any GitHubAuthProviding,
        syncClient: any GitHubSyncProviding,
        actionClient: any GitHubActionProviding,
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

    public func setStateObserver(_ observer: @escaping StateObserver) {
        self.onStateChange = observer
    }

    public func snapshot() async -> AppCoreSnapshot {
        assertNotMainThread()
        return currentState
    }

    public func start() async {
        assertNotMainThread()
        await authCoordinator.setObserver { [weak self] outcome in
            await self?.applyAuthOutcome(outcome)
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
        await workspaceCoordinator.setFocusPinProvider { [weak self] in
            await self?.isActionFocusPinned() ?? false
        }
        let prefs = await preferencesStore.load()
        currentState = AppCoreSnapshot(
            auth: currentState.auth,
            workspace: currentState.workspace,
            action: .idle,
            activity: ActivityLogCoreState(isVisible: prefs.sidebarVisible),
            preferences: prefs
        )
        _ = await activityCoordinator.bootstrap(isVisible: prefs.sidebarVisible)
        _ = await authCoordinator.bootstrap()
    }

    public func recordAPITrace(_ trace: APITraceEvent) async {
        assertNotMainThread()
        await activityCoordinator.recordAPITrace(trace)
    }

    private func applyActivityState(_ activityState: ActivityLogCoreState) async {
        currentState = AppCoreSnapshot(
            auth: currentState.auth,
            workspace: currentState.workspace,
            action: currentState.action,
            activity: activityState,
            preferences: currentState.preferences
        )
        await publishState()
    }

    private func isActionFocusPinned() -> Bool {
        currentState.action.isFocusPinned
    }

    private func applyActionState(_ actionState: ActionState) async {
        let entries = (try? await activityLogStore.recentEntries(
            filter: currentState.activity.filter,
            limit: currentState.activity.maxEntries
        )) ?? []
        currentState = AppCoreSnapshot(
            auth: currentState.auth,
            workspace: currentState.workspace,
            action: actionState,
            activity: ActivityLogCoreState(
                isVisible: currentState.activity.isVisible,
                filter: currentState.activity.filter,
                entries: entries,
                maxEntries: currentState.activity.maxEntries
            ),
            preferences: currentState.preferences
        )
        await publishState()
    }

    private func findTask(by id: TaskCanonicalID) -> RankedTask? {
        if case .success(let queue, _) = currentState.workspace.loadState {
            return queue.rankedTasks.first { $0.id == id }
        }
        return nil
    }

    public func handleUnauthorized(reason: AuthFailureReason = .tokenExpiredOrRevoked) async {
        assertNotMainThread()
        await authCoordinator.handleUnauthorized(reason: reason)
    }

    public func waitForAuthPolling() async {
        await authCoordinator.waitForPollingCompletion()
    }

    public func waitForWorkspaceSync() async {
        await workspaceCoordinator.waitForActiveSync()
    }

    public func prepareCopilotDelegation(owner: String, repo: String) async throws -> RepoCapability {
        assertNotMainThread()
        return try await actionCoordinator.prepareCopilotDelegation(owner: owner, repo: repo)
    }

    public func loadWorkspaceRepositories() async -> [String] {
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

    private func applyWorkspaceState(_ workspaceState: WorkspaceCoreState) async {
        let entries = (try? await activityLogStore.recentEntries(
            filter: currentState.activity.filter,
            limit: currentState.activity.maxEntries
        )) ?? []
        currentState = AppCoreSnapshot(
            auth: currentState.auth,
            workspace: workspaceState,
            action: currentState.action,
            activity: ActivityLogCoreState(
                isVisible: currentState.activity.isVisible,
                filter: currentState.activity.filter,
                entries: entries,
                maxEntries: currentState.activity.maxEntries
            ),
            preferences: currentState.preferences
        )
        await publishState()
    }

    private func applyAuthOutcome(_ outcome: AuthOutcome) async {
        let prefs = await preferencesStore.load()
        let entries = (try? await activityLogStore.recentEntries(
            filter: currentState.activity.filter,
            limit: currentState.activity.maxEntries
        )) ?? []

        switch outcome.state {
        case .signedIn(let user):
            let personalScope = WorkspaceScope.personal(ownerLogin: user.login)
            if outcome.didSwitchAccount {
                await workspaceCoordinator.resetForSignOutOrAccountSwitch()
                _ = await preferencesStore.update { $0.lastWorkspaceScope = personalScope }
            }
            currentSignedInLogin = user.login
            let targetScope = outcome.didSwitchAccount
                ? personalScope
                : (prefs.lastWorkspaceScope ?? currentState.workspace.activeScope ?? personalScope)
            let workspaces = outcome.workspaces.isEmpty ? [WorkspaceSummary(scope: personalScope)] : outcome.workspaces
            currentState = AppCoreSnapshot(
                auth: outcome.state,
                workspace: WorkspaceCoreState(
                    activeScope: targetScope,
                    workspaces: workspaces,
                    loadState: currentState.workspace.loadState
                ),
                action: currentState.action,
                activity: ActivityLogCoreState(
                    isVisible: currentState.activity.isVisible,
                    filter: currentState.activity.filter,
                    entries: entries,
                    maxEntries: currentState.activity.maxEntries
                ),
                preferences: prefs
            )
            await publishState()
            if configuration.enableBackgroundPolling {
                await syncScheduler.setAuthenticated(true)
            }
            await workspaceCoordinator.selectWorkspace(
                targetScope,
                currentUserLogin: user.login,
                workspaces: workspaces,
                trigger: .workspaceSwitch
            )

        case .reauthenticationRequired:
            await syncScheduler.setAuthenticated(false)
            await workspaceCoordinator.cancelAllWork()
            currentState = AppCoreSnapshot(
                auth: outcome.state,
                workspace: currentState.workspace,
                action: currentState.action,
                activity: ActivityLogCoreState(
                    isVisible: currentState.activity.isVisible,
                    filter: currentState.activity.filter,
                    entries: entries,
                    maxEntries: currentState.activity.maxEntries
                )
            )
            await publishState()

        case .signedOut:
            currentSignedInLogin = nil
            await syncScheduler.setAuthenticated(false)
            await workspaceCoordinator.resetForSignOutOrAccountSwitch()
            currentState = AppCoreSnapshot(
                auth: .signedOut,
                workspace: WorkspaceCoreState(),
                action: .idle,
                activity: ActivityLogCoreState(
                    isVisible: currentState.activity.isVisible,
                    filter: currentState.activity.filter,
                    entries: entries,
                    maxEntries: currentState.activity.maxEntries
                )
            )
            await publishState()

        case .unknown, .verifyingDevice:
            currentState = AppCoreSnapshot(
                auth: outcome.state,
                workspace: currentState.workspace,
                action: currentState.action,
                activity: ActivityLogCoreState(
                    isVisible: currentState.activity.isVisible,
                    filter: currentState.activity.filter,
                    entries: entries,
                    maxEntries: currentState.activity.maxEntries
                )
            )
            await publishState()
        }
    }

    public func handle(_ intent: AppIntent) async {
        assertNotMainThread()
        switch intent {
        case .toggleSidebar:
            await activityCoordinator.toggleSidebar()

        case .selectActivityFilter(let filter):
            await activityCoordinator.selectFilter(filter)

        case .copyActivityLog:
            await activityCoordinator.copyRedactedLog()

        case .clearActivityLog:
            do {
                try await activityCoordinator.clearAll()
            } catch {
                await actionCoordinator.reportLocalFailure(
                    summary: "Clearing the Activity Log failed",
                    message: "Couldn't clear the Activity Log: \(error.localizedDescription)",
                    action: "Local.clearActivityLog"
                )
            }

        case .selectWorkspace(let scope):
            guard let login = currentSignedInLogin else { return }
            await workspaceCoordinator.selectWorkspace(scope, currentUserLogin: login, trigger: .workspaceSwitch)

        case .refreshWorkspace:
            await workspaceCoordinator.refresh(trigger: .manual)

        case .updateRankingPolicy(let policy):
            let updated = await preferencesStore.update { $0.rankingPolicy = policy }
            currentState = AppCoreSnapshot(
                auth: currentState.auth,
                workspace: currentState.workspace,
                action: currentState.action,
                activity: currentState.activity,
                preferences: updated
            )
            await workspaceCoordinator.rerankLocally(trigger: .postAction)
            await publishState()

        case .updatePreferences(let prefs):
            let updated = await preferencesStore.update { $0 = prefs }
            currentState = AppCoreSnapshot(
                auth: currentState.auth,
                workspace: currentState.workspace,
                action: currentState.action,
                activity: currentState.activity,
                preferences: updated
            )
            await workspaceCoordinator.rerankLocally(trigger: .postAction)
            await publishState()

        case .clearLocalCache:
            do {
                try await cacheStore.purgeAllCachedData()
            } catch {
                await actionCoordinator.reportLocalFailure(
                    summary: "Clearing the local cache failed",
                    message: "Couldn't clear the local GitHub cache: \(error.localizedDescription)",
                    action: "Local.clearCache"
                )
            }
            await workspaceCoordinator.refresh(trigger: .manual)

        case .unsnoozeAll:
            await actionCoordinator.unsnoozeAll()

        case .openExternalURL(let url):
            do {
                try await urlOpener.openExternalURL(url)
            } catch {
                await actionCoordinator.reportLocalFailure(
                    summary: "Opening a link failed",
                    message: "Couldn't open \(url.host() ?? url.absoluteString) in your browser.",
                    action: "Local.openURL"
                )
            }

        case .copyText(let text):
            await clipboardCopier.copyString(text)

        case .signOut:
            do {
                try await authCoordinator.signOut()
            } catch {
                await actionCoordinator.reportLocalFailure(
                    summary: "Sign out failed",
                    message: error.message,
                    action: "AuthCoordinator.signOut",
                    category: .auth
                )
            }

        case .startDeviceSignIn:
            await authCoordinator.startDeviceSignIn()

        case .cancelSignIn:
            await authCoordinator.cancelSignIn()

        case .copyDeviceCode:
            await authCoordinator.copyVerificationCode()

        case .openDeviceVerificationPage:
            await authCoordinator.openVerificationPage()

        case .skipFocusedTask:
            await workspaceCoordinator.skipFocusedTask()

        case .submitComment(let taskID, let body):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.postComment(
                task: ranked.item,
                scope: scope,
                body: body,
                primarySignalID: ranked.reasons.first?.signalID
            )

        case .submitPRReview(let taskID, let event, let body):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.submitPRReview(
                task: ranked.item,
                scope: scope,
                event: event,
                body: body,
                primarySignalID: ranked.reasons.first?.signalID
            )

        case .closeOrReopenTask(let taskID, let isClosing, let issueReason):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            if isClosing {
                lastClosedTask = ranked.item
            }
            await actionCoordinator.closeOrReopen(
                task: ranked.item,
                scope: scope,
                isClosing: isClosing,
                issueReason: issueReason,
                primarySignalID: ranked.reasons.first?.signalID
            )

        case .undoCloseReopen(let taskID):
            guard let scope = currentState.workspace.activeScope,
                  let target = lastClosedTask,
                  target.canonicalID == taskID
            else { return }
            await actionCoordinator.closeOrReopen(
                task: target,
                scope: scope,
                isClosing: false,
                issueReason: nil
            )
            lastClosedTask = nil

        case .markNotificationRead(let taskID):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.markNotificationRead(
                task: ranked.item,
                scope: scope,
                primarySignalID: ranked.reasons.first?.signalID
            )

        case .assignIssueToCopilot(let taskID, let assignment):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.assignIssueToCopilot(
                task: ranked.item,
                scope: scope,
                assignment: assignment,
                primarySignalID: ranked.reasons.first?.signalID
            )

        case .startStandaloneCopilotTask(let owner, let repo, let request):
            guard let scope = currentState.workspace.activeScope, let login = currentSignedInLogin else { return }
            await actionCoordinator.startStandaloneCopilotTask(
                owner: owner,
                repo: repo,
                scope: scope,
                accountLogin: login,
                request: request
            )

        case .snoozeTask(let taskID, let until):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.snooze(
                task: ranked.item,
                scope: scope,
                until: until,
                primarySignalID: ranked.reasons.first?.signalID
            )

        case .unsnoozeTask(let taskID):
            await actionCoordinator.unsnooze(canonicalID: taskID)

        case .resetActionState:
            await actionCoordinator.resetToIdle()

        case .rejectInvalidRequest(let summary, let message, let preservedDraft):
            await actionCoordinator.rejectInvalidRequest(
                summary: summary,
                message: message,
                preservedDraft: preservedDraft
            )
        }
    }

    public func handleLifecycle(_ event: AppLifecycleEvent) async {
        assertNotMainThread()
        await syncScheduler.handleLifecycle(event)
        if event == .willTerminate {
            await shutdown()
        }
    }

    public func shutdown() async {
        assertNotMainThread()
        await syncScheduler.stop()
        await workspaceCoordinator.cancelAllWork()
    }

    private func publishState() async {
        let snoozes = (try? await userStateStore.allActiveSnoozes(now: now())) ?? []
        let snapshotWithSnoozes = AppCoreSnapshot(
            auth: currentState.auth,
            workspace: currentState.workspace,
            action: currentState.action,
            activity: currentState.activity,
            preferences: currentState.preferences,
            snoozedTasks: snoozes
        )
        currentState = snapshotWithSnoozes
        await onStateChange(snapshotWithSnoozes)
    }
}
