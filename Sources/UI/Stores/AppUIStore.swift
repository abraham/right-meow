public import Foundation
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
    case openExternalURL(URL)
}

/// Thin @MainActor store holding only immutable pre-formatted snapshots; zero business logic or I/O.
@MainActor
@Observable
public final class AppUIStore {
    public private(set) var snapshot: AppDisplaySnapshot = .initial
    public var dismissedWarningSignature: String?
    public var isWorkspaceSwitcherPresented: Bool = false
    public var didRecentlyCopyDeviceCode: Bool = false

    private let dispatchHandler: @Sendable (UIIntent) -> Void
    private var copyResetTask: Task<Void, Never>?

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

    public func toggleWorkspaceSwitcher() {
        isWorkspaceSwitcherPresented.toggle()
    }

    public func markDeviceCodeCopied() {
        didRecentlyCopyDeviceCode = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_200))
            guard !Task.isCancelled else { return }
            self?.didRecentlyCopyDeviceCode = false
        }
    }

    public func send(_ intent: UIIntent) {
        if case .copyDeviceCode = intent {
            markDeviceCodeCopied()
        } else if case .openDeviceVerificationPage = intent {
            markDeviceCodeCopied()
        }
        dispatchHandler(intent)
    }
}
