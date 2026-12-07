public import SwiftUI
public import Domain

/// Bottom-of-window error capsule for failed actions that no sheet or composer is showing.
public struct ActionFailureBanner: View {
    private let error: ActionErrorDisplay
    private let onDismiss: () -> Void

    public init(error: ActionErrorDisplay, onDismiss: @escaping () -> Void) {
        self.error = error
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.blocker)
                .accessibilityHidden(true)
            Text(error.message)
                .font(.callout.weight(.medium))
                .lineLimit(3)
                .textSelection(.enabled)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss error")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: Theme.cardMaxWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.bannerCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.bannerCornerRadius)
                .stroke(Theme.blocker.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(UIAccessibilityID.actionFailureBanner)
    }
}
