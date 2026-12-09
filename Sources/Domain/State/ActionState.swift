package import Foundation

package struct ConfirmationDescriptor: Equatable, Sendable {
    package let title: String
    package let message: String
    package let confirmLabel: String
    package let isDestructive: Bool

    package init(title: String, message: String, confirmLabel: String, isDestructive: Bool = false) {
        self.title = title
        self.message = message
        self.confirmLabel = confirmLabel
        self.isDestructive = isDestructive
    }
}

package struct SuccessFeedback: Equatable, Sendable {
    package let message: String
    package let undoLabel: String?

    package init(message: String, undoLabel: String? = nil) {
        self.message = message
        self.undoLabel = undoLabel
    }
}

package struct ActionErrorDisplay: Equatable, Sendable {
    package let message: String
    package let isRetryable: Bool
    package let actionLabel: String?
    package let actionURL: URL?

    package init(
        message: String,
        isRetryable: Bool = true,
        actionLabel: String? = nil,
        actionURL: URL? = nil
    ) {
        self.message = message
        self.isRetryable = isRetryable
        self.actionLabel = actionLabel
        self.actionURL = actionURL
    }
}

package enum ActionState: Equatable, Sendable {
    case idle
    case confirming(ConfirmationDescriptor)
    case submitting(label: String)
    case succeeded(SuccessFeedback)
    case failed(ActionErrorDisplay, preservedDraft: String?)

    package var isFocusPinned: Bool {
        self != .idle
    }
}
