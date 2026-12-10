import Domain
import Foundation
import GitHubAPI
import Storage

// MARK: - AppIntent handling, grouped by area (routed from `handle(_:)`)

extension AppContainer {
    /// Device Flow / bring-your-own-token sign-in and sign-out.
    func handleAuthIntent(_ intent: AppIntent) async {
        switch intent {
        case .startDeviceSignIn:
            await authCoordinator.startDeviceSignIn()

        case .signInWithToken(let token):
            if case .failed = currentState.action {
                await actionCoordinator.resetToIdle()
            }
            do {
                try await authCoordinator.signInWithToken(token)
            } catch {
                await actionCoordinator.reportLocalFailure(
                    summary: "Token sign-in failed",
                    message: error.message,
                    action: "AuthCoordinator.signInWithToken",
                    category: .auth,
                    isRetryable: false
                )
            }

        case .cancelSignIn:
            await authCoordinator.cancelSignIn()

        case .copyDeviceCode:
            await authCoordinator.copyVerificationCode()

        case .openDeviceVerificationPage:
            if case .failed = currentState.action {
                await actionCoordinator.resetToIdle()
            }
            do {
                try await authCoordinator.openVerificationPage()
            } catch {
                let address =
                    if case .verifyingDevice(let challenge, _) = currentState.auth {
                        challenge.verificationURI.absoluteString
                    } else {
                        "github.com/login/device"
                    }
                await actionCoordinator.reportLocalFailure(
                    summary: "Opening the GitHub verification page failed",
                    message:
                        "Couldn't open your browser. Go to \(address) and paste the code (it's on your clipboard).",
                    action: "Local.openURL",
                    category: .auth
                )
            }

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

        default:
            assertionFailure("\(intent) was routed to handleAuthIntent")
        }
    }

    /// Activity Log sidebar.
    func handleActivityIntent(_ intent: AppIntent) async {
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

        default:
            assertionFailure("\(intent) was routed to handleActivityIntent")
        }
    }

    /// Workspace selection, refresh, ranking preferences, and the local cache.
    func handleWorkspaceIntent(_ intent: AppIntent) async {
        switch intent {
        case .selectWorkspace(let scope):
            guard let login = currentSignedInLogin else { return }
            await workspaceCoordinator.selectWorkspace(scope, currentUserLogin: login, trigger: .workspaceSwitch)

        case .refreshWorkspace:
            await workspaceCoordinator.refresh(trigger: .manual)

        case .skipFocusedTask:
            await workspaceCoordinator.skipFocusedTask()

        case .unskipAllTasks:
            await workspaceCoordinator.unskipAllTasks()

        case .updateRankingPolicy(let policy):
            let updated = await preferencesStore.update { $0.rankingPolicy = policy }
            currentState.preferences = updated
            await workspaceCoordinator.rerankLocally(trigger: .postAction)
            await publishState()

        case .updatePreferences(let prefs):
            let updated = await preferencesStore.update { $0 = prefs }
            currentState.preferences = updated
            await eventStreamCoordinator.setUserEnabled(updated.liveEventStreamingEnabled)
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

        default:
            assertionFailure("\(intent) was routed to handleWorkspaceIntent")
        }
    }

    /// GitHub write actions, snoozes, and action-state resets.
    func handleTaskActionIntent(_ intent: AppIntent) async {
        switch intent {
        case .submitComment(let taskID, let body):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.postComment(
                task: ranked.item,
                scope: scope,
                body: body,
                primarySignalID: ranked.primarySignalID
            )

        case .submitPRReview(let taskID, let event, let body):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.submitPRReview(
                task: ranked.item,
                scope: scope,
                event: event,
                body: body,
                primarySignalID: ranked.primarySignalID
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
                primarySignalID: ranked.primarySignalID
            )

        case .mergePullRequest(let taskID, let method, let expectedHeadSHA):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.mergePullRequest(
                task: ranked.item,
                scope: scope,
                method: method,
                expectedHeadSHA: expectedHeadSHA,
                primarySignalID: ranked.primarySignalID
            )

        case .approveWorkflows(let taskID):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.approveWorkflows(
                task: ranked.item,
                scope: scope,
                primarySignalID: ranked.primarySignalID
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
                issueReason: nil,
                shouldMarkNotificationDone: false
            )
            lastClosedTask = nil

        case .markNotificationDone(let taskID):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.markNotificationDone(
                task: ranked.item,
                scope: scope,
                primarySignalID: ranked.primarySignalID
            )

        case .assignIssueToCopilot(let taskID, let assignment):
            guard let scope = currentState.workspace.activeScope, let ranked = findTask(by: taskID) else { return }
            await actionCoordinator.assignIssueToCopilot(
                task: ranked.item,
                scope: scope,
                assignment: assignment,
                primarySignalID: ranked.primarySignalID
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
                primarySignalID: ranked.primarySignalID
            )

        case .unsnoozeTask(let taskID):
            await actionCoordinator.unsnooze(canonicalID: taskID)

        case .unsnoozeAll:
            await actionCoordinator.unsnoozeAll()

        case .resetActionState:
            await actionCoordinator.resetToIdle()

        case .rejectInvalidRequest(let summary, let message, let preservedDraft):
            await actionCoordinator.rejectInvalidRequest(
                summary: summary,
                message: message,
                preservedDraft: preservedDraft
            )

        default:
            assertionFailure("\(intent) was routed to handleTaskActionIntent")
        }
    }

    /// Opening links and copying text.
    func handleSystemIntent(_ intent: AppIntent) async {
        switch intent {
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

        default:
            assertionFailure("\(intent) was routed to handleSystemIntent")
        }
    }
}
