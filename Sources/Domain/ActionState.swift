public struct ConfirmationDescriptor: Equatable, Sendable {
    public let title: String
    public let message: String
    public let confirmLabel: String
    public let isDestructive: Bool

    public init(title: String, message: String, confirmLabel: String, isDestructive: Bool = false) {
        self.title = title
        self.message = message
        self.confirmLabel = confirmLabel
        self.isDestructive = isDestructive
    }
}

public struct SuccessFeedback: Equatable, Sendable {
    public let message: String
    public let undoLabel: String?

    public init(message: String, undoLabel: String? = nil) {
        self.message = message
        self.undoLabel = undoLabel
    }
}

public struct ActionErrorDisplay: Equatable, Sendable {
    public let message: String
    public let isRetryable: Bool

    public init(message: String, isRetryable: Bool = true) {
        self.message = message
        self.isRetryable = isRetryable
    }
}

public enum ActionState: Equatable, Sendable {
    case idle
    case confirming(ConfirmationDescriptor)
    case submitting(label: String)
    case succeeded(SuccessFeedback)
    case failed(ActionErrorDisplay, preservedDraft: String?)

    public var isFocusPinned: Bool {
        self != .idle
    }
}
