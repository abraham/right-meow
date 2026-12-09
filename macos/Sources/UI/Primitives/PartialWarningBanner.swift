package import Domain
package import SwiftUI

/// Dismissible amber banner surfacing partial API failures, rate limits, SAML SSO notices, or stale-cache retry actions without blocking focus.
package struct PartialWarningBanner: View {
    private let title: String
    private let warnings: [PartialWarning]
    private let retryLabel: String?
    private let onRetry: (() -> Void)?
    private let onDetails: () -> Void
    private let onDismiss: () -> Void

    package init(
        title: String = "Partial results",
        warnings: [PartialWarning],
        retryLabel: String? = nil,
        onRetry: (() -> Void)? = nil,
        onDetails: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.title = title
        self.warnings = warnings
        self.retryLabel = retryLabel
        self.onRetry = onRetry
        self.onDetails = onDetails
        self.onDismiss = onDismiss
    }

    package var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.badgeLabel.weight(.semibold))
                Text(warnings.map(\.message).joined(separator: "; "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if let retryLabel, let onRetry {
                    Button(retryLabel, action: onRetry)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }

                Button("Details", action: onDetails)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss partial warning banner")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: Theme.cardMaxWidth)
        .background(
            Theme.warning.opacity(0.12),
            in: RoundedRectangle(cornerRadius: Theme.bannerCornerRadius)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.bannerCornerRadius)
                .stroke(Theme.warning.opacity(0.35), lineWidth: 1)
        )
    }
}
