public import Observation
public import Domain

public enum UIIntent: Equatable, Sendable {
    case startDeviceSignIn
    case cancelSignIn
    case copyDeviceCode
    case openDeviceVerificationPage
    case signOut
    case selectWorkspace(WorkspaceScope)
    case refreshWorkspace
    case updateRankingPolicy(RankingPolicy)
    case toggleSidebar
    case selectActivityFilter(ActivityFilter)
    case clearActivityLog
    case skipFocusedTask
}

/// Thin @MainActor store holding only immutable pre-formatted snapshots; zero business logic or I/O.
@MainActor
@Observable
public final class AppUIStore {
    public private(set) var snapshot: AppDisplaySnapshot = .initial
    public var dismissedWarningSignature: String?

    private let dispatchHandler: @Sendable (UIIntent) -> Void

    public init(dispatchHandler: @escaping @Sendable (UIIntent) -> Void) {
        self.dispatchHandler = dispatchHandler
    }

    public func commit(_ newSnapshot: AppDisplaySnapshot) {
        guard snapshot != newSnapshot else { return }
        snapshot = newSnapshot
    }

    public func dismissWarnings(signature: String) {
        dismissedWarningSignature = signature
    }

    public func send(_ intent: UIIntent) {
        dispatchHandler(intent)
    }
}
