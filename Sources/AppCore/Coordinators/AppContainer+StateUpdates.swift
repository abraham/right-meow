import Domain
import Foundation
import Storage

// MARK: - Merging coordinator state into the published AppCoreSnapshot

extension AppContainer {
    func applyActivityState(_ activityState: ActivityLogCoreState) async {
        currentState = AppCoreSnapshot(
            auth: currentState.auth,
            workspace: currentState.workspace,
            action: currentState.action,
            activity: activityState,
            preferences: currentState.preferences
        )
        await publishState()
    }

    func isActionFocusPinned() -> Bool {
        currentState.action.isFocusPinned
    }

    func applyActionState(_ actionState: ActionState) async {
        let entries =
            (try? await activityLogStore.recentEntries(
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

    func findTask(by id: TaskCanonicalID) -> RankedTask? {
        if case .success(let queue, _) = currentState.workspace.loadState {
            return queue.rankedTasks.first { $0.id == id }
        }
        return nil
    }

    func applyWorkspaceState(_ workspaceState: WorkspaceCoreState) async {
        let entries =
            (try? await activityLogStore.recentEntries(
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

    func applyAuthOutcome(_ outcome: AuthOutcome) async {
        let prefs = await preferencesStore.load()
        let entries =
            (try? await activityLogStore.recentEntries(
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
            let targetScope =
                outcome.didSwitchAccount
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

    func publishState() async {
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
