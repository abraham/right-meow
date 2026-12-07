public import Foundation
public import Domain
public import GitHubAPI

public struct AppConfiguration: Equatable, Sendable {
    /// Public GitHub OAuth Device Flow Client ID for Right Meow (no client secret is used).
    public static let defaultOAuthClientID = "Ov23ctLPYoMlc3t2I4pm"

    public let oauthClientID: String
    public let appVersion: String
    public let isUITesting: Bool
    public let enableBackgroundPolling: Bool

    public init(
        oauthClientID: String,
        appVersion: String = "0.1.0",
        isUITesting: Bool = false,
        enableBackgroundPolling: Bool = true
    ) {
        self.oauthClientID = oauthClientID
        self.appVersion = appVersion
        self.isUITesting = isUITesting
        self.enableBackgroundPolling = enableBackgroundPolling
    }
}

public enum AppLifecycleEvent: Equatable, Sendable {
    case didBecomeActive
    case didResignActive
    case didWakeFromSleep
    case networkChanged(isOnline: Bool)
    case willTerminate
}

public enum AppIntent: Equatable, Sendable {
    case startDeviceSignIn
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
    case openExternalURL(URL)
    case copyText(String)
    case submitComment(taskID: TaskCanonicalID, body: String)
    case submitPRReview(taskID: TaskCanonicalID, event: ReviewEvent, body: String?)
    case closeOrReopenTask(taskID: TaskCanonicalID, isClosing: Bool, issueReason: IssueStateReason?)
    case undoCloseReopen(taskID: TaskCanonicalID)
    case markNotificationRead(taskID: TaskCanonicalID)
    case assignIssueToCopilot(taskID: TaskCanonicalID, assignment: CopilotIssueAssignment)
    case startStandaloneCopilotTask(owner: String, repo: String, request: StartCopilotTaskRequest)
    case snoozeTask(taskID: TaskCanonicalID, until: Date)
    case unsnoozeTask(TaskCanonicalID)
    case resetActionState
    /// A UI request that failed validation before reaching GitHub; surfaced as a failed action instead of being dropped.
    case rejectInvalidRequest(summary: String, message: String, preservedDraft: String?)
}
