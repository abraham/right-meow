package import AppCore
package import Domain
package import UI

/// Where a `UIIntent` goes once it leaves the UI layer.
package enum IntentRoute: Equatable, Sendable {
    /// Handled by `AppContainer.handle(_:)`.
    case core(AppIntent)
    /// Request/response lookups whose results are applied straight back onto the UI store.
    case prepareCopilotDelegation(owner: String, repo: String)
    case loadCopilotRepositories
    case preparePullRequestMerge(taskID: TaskCanonicalID, owner: String, repo: String, number: Int)
    /// Re-attempts opening local storage after a startup failure; handled before any container exists.
    case retryStartup
}

/// Pure translation from UI-layer intents to AppCore intents.
package enum IntentTranslator {
    package static func route(for intent: UIIntent) -> IntentRoute {
        switch intent {
        case .prepareCopilotDelegation(let owner, let repo):
            .prepareCopilotDelegation(owner: owner, repo: repo)
        case .loadCopilotRepositories:
            .loadCopilotRepositories
        case .preparePullRequestMerge(let taskID, let owner, let repo, let number):
            .preparePullRequestMerge(taskID: taskID, owner: owner, repo: repo, number: number)
        case .retryStartup:
            .retryStartup
        case .startDeviceSignIn: .core(.startDeviceSignIn)
        case .signInWithToken(let token): .core(.signInWithToken(token))
        case .cancelSignIn: .core(.cancelSignIn)
        case .copyDeviceCode: .core(.copyDeviceCode)
        case .openDeviceVerificationPage: .core(.openDeviceVerificationPage)
        case .signOut: .core(.signOut)
        case .selectWorkspace(let scope): .core(.selectWorkspace(scope))
        case .refreshWorkspace: .core(.refreshWorkspace)
        case .updateRankingPolicy(let policy): .core(.updateRankingPolicy(policy))
        case .updatePreferences(let prefs): .core(.updatePreferences(prefs))
        case .clearLocalCache: .core(.clearLocalCache)
        case .unsnoozeAll: .core(.unsnoozeAll)
        case .toggleSidebar: .core(.toggleSidebar)
        case .selectActivityFilter(let filter): .core(.selectActivityFilter(filter))
        case .copyActivityLog: .core(.copyActivityLog)
        case .clearActivityLog: .core(.clearActivityLog)
        case .skipFocusedTask: .core(.skipFocusedTask)
        case .unskipAllTasks: .core(.unskipAllTasks)
        case .openExternalURL(let url): .core(.openExternalURL(url))
        case .copyText(let text): .core(.copyText(text))
        case .submitComment(let taskID, let body):
            .core(.submitComment(taskID: taskID, body: body))
        case .submitPRReview(let taskID, let event, let body):
            .core(.submitPRReview(taskID: taskID, event: event, body: body))
        case .confirmCloseOrReopen(let taskID, let isClosing, let reason):
            .core(.closeOrReopenTask(taskID: taskID, isClosing: isClosing, issueReason: reason))
        case .confirmMerge(let taskID, let method, let expectedHeadSHA):
            .core(.mergePullRequest(taskID: taskID, method: method, expectedHeadSHA: expectedHeadSHA))
        case .approveWorkflows(let taskID):
            .core(.approveWorkflows(taskID: taskID))
        case .undoCloseReopen(let taskID): .core(.undoCloseReopen(taskID: taskID))
        case .markNotificationDone(let taskID): .core(.markNotificationDone(taskID: taskID))
        case .submitCopilotDelegation(let submission): .core(copilotDelegationIntent(for: submission))
        case .snoozeFocusedTask(let taskID, let until): .core(.snoozeTask(taskID: taskID, until: until))
        case .unsnoozeTask(let taskID): .core(.unsnoozeTask(taskID))
        case .resetActionState: .core(.resetActionState)
        }
    }

    static func copilotDelegationIntent(for submission: CopilotDelegationSubmission) -> AppIntent {
        switch submission.mode {
        case .assignIssue:
            guard let taskID = submission.taskID else {
                return .rejectInvalidRequest(
                    summary: "Copilot assignment failed",
                    message: "No issue is selected to assign to Copilot.",
                    preservedDraft: submission.instructionsOrPrompt
                )
            }
            return .assignIssueToCopilot(
                taskID: taskID,
                assignment: CopilotIssueAssignment(
                    targetRepo: submission.targetRepository,
                    baseBranch: submission.baseBranch,
                    customInstructions: submission.instructionsOrPrompt,
                    customAgent: submission.customAgent,
                    model: submission.model
                )
            )

        case .standaloneTask:
            guard let (owner, repo) = splitRepositoryFullName(submission.targetRepository) else {
                return .rejectInvalidRequest(
                    summary: "Starting Copilot task failed",
                    message: "“\(submission.targetRepository)” isn’t a valid repository. Use the owner/name format.",
                    preservedDraft: submission.instructionsOrPrompt
                )
            }
            return .startStandaloneCopilotTask(
                owner: owner,
                repo: repo,
                request: StartCopilotTaskRequest(
                    prompt: submission.instructionsOrPrompt,
                    baseRef: submission.baseBranch,
                    model: submission.model,
                    customAgent: submission.customAgent,
                    createPullRequest: true
                )
            )
        }
    }

    static func splitRepositoryFullName(_ fullName: String) -> (owner: String, repo: String)? {
        let parts = fullName.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }
}
