package import SwiftUI

/// Geometry-matched loading skeleton mirroring the Focus Card anatomy to eliminate layout jump on arrival.
package struct FocusCardSkeletonView: View {
    private let statusMessage: String?

    package init(statusMessage: String? = nil) {
        self.statusMessage = statusMessage
    }

    package var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 16) {
                // Meta row
                HStack {
                    skeletonBar(width: 220, height: 12)
                    Spacer()
                    skeletonBar(width: 96, height: 22, cornerRadius: 6)
                }

                // Title
                VStack(alignment: .leading, spacing: 8) {
                    skeletonBar(width: 480, height: 20)
                    skeletonBar(width: 310, height: 20)
                }

                // Reason chips
                HStack(spacing: 8) {
                    skeletonBar(width: 120, height: 26, cornerRadius: Theme.badgeCornerRadius)
                    skeletonBar(width: 140, height: 26, cornerRadius: Theme.badgeCornerRadius)
                }

                // Context bullets
                VStack(alignment: .leading, spacing: 8) {
                    skeletonBar(width: 420, height: 13)
                    skeletonBar(width: 360, height: 13)
                    skeletonBar(width: 280, height: 13)
                }

                Divider()

                // Action bar
                HStack(spacing: 10) {
                    skeletonBar(width: 90, height: 28, cornerRadius: 7)
                    skeletonBar(width: 90, height: 28, cornerRadius: 7)
                    skeletonBar(width: 120, height: 28, cornerRadius: 7)
                    Spacer()
                    skeletonBar(width: 84, height: 28, cornerRadius: 7)
                }
            }
            .padding(24)
            .frame(maxWidth: Theme.cardMaxWidth, alignment: .leading)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardCornerRadius)
                    .stroke(Theme.hairline, lineWidth: 0.5)
            )
            .shadow(color: Theme.cardShadowColor.opacity(0.6), radius: 2, y: 1)
            .shadow(color: Theme.cardShadowColor, radius: 14, y: 5)
            .shimmer(active: true)

            if let statusMessage, !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusMessage ?? "Loading tasks")
    }

    private func skeletonBar(width: CGFloat, height: CGFloat, cornerRadius: CGFloat = 5) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color.primary.opacity(0.09))
            .frame(maxWidth: width, minHeight: height, maxHeight: height)
    }
}
