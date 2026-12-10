package import Domain
package import Foundation

package struct AppConfiguration: Equatable, Sendable {
    /// Public GitHub OAuth Device Flow Client ID for Right Meow (no client secret is used).
    package static let defaultOAuthClientID = "Ov23ctLPYoMlc3t2I4pm"

    package let oauthClientID: String
    package let appVersion: String
    package let isUITesting: Bool
    package let enableBackgroundPolling: Bool

    package init(
        oauthClientID: String,
        appVersion: String = AppVersion.fallback,
        isUITesting: Bool = false,
        enableBackgroundPolling: Bool = true
    ) {
        self.oauthClientID = oauthClientID
        self.appVersion = appVersion
        self.isUITesting = isUITesting
        self.enableBackgroundPolling = enableBackgroundPolling
    }
}

package enum AppLifecycleEvent: Equatable, Sendable {
    case didBecomeActive
    case didResignActive
    case willSleep
    case didWakeFromSleep
    case networkChanged(isOnline: Bool)
    case willTerminate
}

package enum AppIntent: Equatable, Sendable {
    case startDeviceSignIn
    /// Signs in with a user-supplied token (`gh auth token` or a classic personal access token).
    case signInWithToken(String)
    case cancelSignIn
    case copyDeviceCode
    case openDeviceVerificationPage
    case signOut
    case selectWorkspace(WorkspaceScope)
    case refreshWorkspace
    case updateRankingPolicy(RankingPolicy)
    case updatePreferences(AppPreferences)
    case clearLocalCache
    case unsnoozeAll
    case toggleSidebar
    case selectActivityFilter(ActivityFilter)
    case copyActivityLog
    case clearActivityLog
    case skipFocusedTask
    case unskipAllTasks
    case openExternalURL(URL)
    case copyText(String)
    case submitComment(taskID: TaskCanonicalID, body: String)
    case submitPRReview(taskID: TaskCanonicalID, event: ReviewEvent, body: String?)
    case closeOrReopenTask(taskID: TaskCanonicalID, isClosing: Bool, issueReason: IssueStateReason?)
    case mergePullRequest(taskID: TaskCanonicalID, method: MergeMethod, expectedHeadSHA: String)
    case approveWorkflows(taskID: TaskCanonicalID)
    case undoCloseReopen(taskID: TaskCanonicalID)
    case markNotificationDone(taskID: TaskCanonicalID)
    case assignIssueToCopilot(taskID: TaskCanonicalID, assignment: CopilotIssueAssignment)
    case startStandaloneCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest)
    case snoozeTask(taskID: TaskCanonicalID, until: Date)
    case unsnoozeTask(TaskCanonicalID)
    case resetActionState
    /// A UI request that failed validation before reaching GitHub; surfaced as a failed action instead of being dropped.
    case rejectInvalidRequest(summary: String, message: String, preservedDraft: String?)
}
