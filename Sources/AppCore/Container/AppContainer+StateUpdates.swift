import Domain
import Foundation
import Storage

// MARK: - Merging coordinator state into the published AppCoreSnapshot

extension AppContainer {
    func applyActivityState(_ activityState: ActivityLogCoreState) async {
        currentState.activity = activityState
        await publishState()
    }

    func applyEventStreamsState(_ eventStreamsState: EventStreamsCoreState) async {
        guard currentState.eventStreams != eventStreamsState else { return }
        currentState.eventStreams = eventStreamsState
        // Routine stream state transitions don't touch snoozes, and ActivityCoordinator already pushes
        // its own updates on writes — avoid redundant SQLite reads here.
        await onStateChange(currentState)
    }

    func isActionFocusPinned() -> Bool {
        currentState.action.isFocusPinned
    }

    func applyActionState(_ actionState: ActionState) async {
        currentState.action = actionState
        currentState.activity = await activityCoordinator.reloadedState()
        await publishState()
    }

    func findTask(by id: TaskCanonicalID) -> RankedTask? {
        if case .success(let queue, _) = currentState.workspace.loadState {
            return queue.rankedTasks.first { $0.id == id }
        }
        return nil
    }

    func applyWorkspaceState(_ workspaceState: WorkspaceCoreState) async {
        currentState.workspace = workspaceState
        currentState.activity = await activityCoordinator.reloadedState()
        await publishState()

        // Reconcile live PR streams asynchronously at `.utility` priority so workspace rendering never blocks on SSE.
        let queue: FocusQueueState? =
            switch workspaceState.loadState {
            case .success(let q, _): q
            case .failure(_, let previous, _): previous
            case .initial, .loading: nil
            }
        let streamCoordinator = eventStreamCoordinator
        eventStreamTargetSyncTask?.cancel()
        eventStreamTargetSyncTask = Task.detached(priority: .utility) {
            await streamCoordinator.updateTargets(from: queue)
        }
    }

    func cleanupStreamsBeforeSessionInvalidation() async {
        eventStreamTargetSyncTask?.cancel()
        eventStreamTargetSyncTask = nil
        await eventStreamCoordinator.resetForSignOutOrAccountSwitch()
    }

    func applyAuthOutcome(_ outcome: AuthOutcome) async {
        let prefs = await preferencesStore.load()

        switch outcome.state {
        case .signedIn(let user):
            // A device-flow failure (e.g. the browser didn't open) must not follow the user into the main window.
            if case .verifyingDevice = currentState.auth, case .failed = currentState.action {
                await actionCoordinator.resetToIdle()
            }
            let personalScope = WorkspaceScope.personal(ownerLogin: user.login)
            if outcome.didSwitchAccount {
                await eventStreamCoordinator.resetForSignOutOrAccountSwitch()
                await workspaceCoordinator.resetForSignOutOrAccountSwitch()
                _ = await preferencesStore.update { $0.lastWorkspaceScope = personalScope }
            }
            currentSignedInLogin = user.login
            let targetScope =
                outcome.didSwitchAccount
                ? personalScope
                : (prefs.lastWorkspaceScope ?? currentState.workspace.activeScope ?? personalScope)
            let workspaces = outcome.workspaces.isEmpty ? [WorkspaceSummary(scope: personalScope)] : outcome.workspaces
            currentState.workspace = WorkspaceCoreState(
                activeScope: targetScope,
                workspaces: workspaces,
                loadState: currentState.workspace.loadState
            )
            await publishAuthState(outcome.state, preferences: prefs)
            if configuration.enableBackgroundPolling {
                await syncScheduler.setAuthenticated(true)
                await eventStreamCoordinator.setAuthenticated(
                    true, userEnabled: prefs.liveEventStreamingEnabled)
            }
            await workspaceCoordinator.selectWorkspace(
                targetScope,
                currentUserLogin: user.login,
                workspaces: workspaces,
                trigger: .workspaceSwitch
            )

        case .reauthenticationRequired:
            await syncScheduler.setAuthenticated(false)
            await eventStreamCoordinator.setAuthenticated(
                false, userEnabled: prefs.liveEventStreamingEnabled)
            await workspaceCoordinator.cancelAllWork()
            await publishAuthState(outcome.state, preferences: prefs)

        case .signedOut:
            currentSignedInLogin = nil
            eventStreamTargetSyncTask?.cancel()
            eventStreamTargetSyncTask = nil
            await syncScheduler.setAuthenticated(false)
            await eventStreamCoordinator.resetForSignOutOrAccountSwitch()
            await workspaceCoordinator.resetForSignOutOrAccountSwitch()
            currentState.workspace = WorkspaceCoreState()
            currentState.action = .idle
            await publishAuthState(.signedOut, preferences: prefs)

        case .unknown, .verifyingDevice:
            await publishAuthState(outcome.state, preferences: prefs)
        }
    }

    private func publishAuthState(_ auth: AuthState, preferences: AppPreferences) async {
        currentState.auth = auth
        currentState.preferences = preferences
        currentState.activity = await activityCoordinator.reloadedState()
        await publishState()
    }

    func publishState() async {
        currentState.snoozedTasks = (try? await userStateStore.allActiveSnoozes(now: now())) ?? []
        await onStateChange(currentState)
    }
}
