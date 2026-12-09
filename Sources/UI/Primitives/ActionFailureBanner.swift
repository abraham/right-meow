package import Domain
package import SwiftUI

/// Bottom-of-window error capsule for failed actions that no sheet or composer is showing.
package struct ActionFailureBanner: View {
    private let error: ActionErrorDisplay
    private let onOpenActionURL: ((URL) -> Void)?
    private let onDismiss: () -> Void

    package init(
        error: ActionErrorDisplay,
        onOpenActionURL: ((URL) -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.error = error
        self.onOpenActionURL = onOpenActionURL
        self.onDismiss = onDismiss
    }

    package var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.blocker)
                .accessibilityHidden(true)
            Text(error.message)
                .font(.callout.weight(.medium))
                .lineLimit(3)
                .textSelection(.enabled)
            if let actionURL = error.actionURL, let onOpenActionURL {
                Button(error.actionLabel ?? "Open") {
                    onOpenActionURL(actionURL)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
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
