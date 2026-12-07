package import Domain
package import SwiftUI

/// Calm fatal-error recovery card shown when `AsyncState.failure` has no cached fallback snapshot.
package struct ErrorRecoveryView: View {
    private let error: UIErrorDisplay
    private let retry: RetryDescriptor
    private let onRetry: () -> Void
    private let onOpenActivityLog: () -> Void

    package init(
        error: UIErrorDisplay,
        retry: RetryDescriptor,
        onRetry: @escaping () -> Void,
        onOpenActivityLog: @escaping () -> Void
    ) {
        self.error = error
        self.retry = retry
        self.onRetry = onRetry
        self.onOpenActivityLog = onOpenActivityLog
    }

    package var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 36))
                .foregroundStyle(Theme.blocker)
                .accessibilityHidden(true)

            Text(error.title)
                .font(Typography.cardTitle)
                .multilineTextAlignment(.center)

            Text(error.message)
                .font(Typography.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            HStack(spacing: 10) {
                Button(retry.label, action: onRetry)
                    .buttonStyle(.borderedProminent)

                Button("Open Activity Log", action: onOpenActivityLog)
                    .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: Theme.cardMaxWidth)
    }
}
