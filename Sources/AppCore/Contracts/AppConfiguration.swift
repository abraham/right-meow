public import Foundation
public import Domain

public struct AppConfiguration: Equatable, Sendable {
    public let oauthClientID: String
    public let appVersion: String
    public let isUITesting: Bool

    public init(oauthClientID: String, appVersion: String = "0.1.0", isUITesting: Bool = false) {
        self.oauthClientID = oauthClientID
        self.appVersion = appVersion
        self.isUITesting = isUITesting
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
    case clearActivityLog
    case skipFocusedTask
    case openExternalURL(URL)
    case copyText(String)
}
