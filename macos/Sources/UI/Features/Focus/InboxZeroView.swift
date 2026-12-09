package import SwiftUI

/// Screen 6: Main Focus Screen — `.success` Empty / All Caught Up (`docs/design.md`).
package struct InboxZeroView: View {
    private let scopeTitle: String
    private let snoozedCount: Int
    private let skippedCount: Int
    private let onCheckAgain: () -> Void
    private let onNewCopilotTask: () -> Void
    private let onViewSnoozed: () -> Void
    private let onShowSkipped: () -> Void

    package init(
        scopeTitle: String,
        snoozedCount: Int,
        skippedCount: Int = 0,
        onCheckAgain: @escaping () -> Void,
        onNewCopilotTask: @escaping () -> Void = {},
        onViewSnoozed: @escaping () -> Void = {},
        onShowSkipped: @escaping () -> Void = {}
    ) {
        self.scopeTitle = scopeTitle
        self.snoozedCount = snoozedCount
        self.skippedCount = skippedCount
        self.onCheckAgain = onCheckAgain
        self.onNewCopilotTask = onNewCopilotTask
        self.onViewSnoozed = onViewSnoozed
        self.onShowSkipped = onShowSkipped
    }

    package var body: some View {
        VStack(spacing: 16) {
            ZStack {
                CatMascotView(mood: .happy)
                CompletionBurstView()
                    .offset(x: 42, y: -14)
            }

            VStack(spacing: 6) {
                Text("All caught up in \(scopeTitle)")
                    .font(Typography.cardTitle)
                    .accessibilityIdentifier(UIAccessibilityID.inboxZeroTitle)
                Text("No issues, PR blockers, reviews, mentions, or Copilot sessions need attention.")
                    .font(Typography.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            HStack(spacing: 10) {
                Button(action: onCheckAgain) {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)

                Button(action: onNewCopilotTask) {
                    Label("New Copilot Task", systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)

            if snoozedCount > 0 {
                HStack(spacing: 6) {
                    Text("\(snoozedCount) snoozed \(snoozedCount == 1 ? "task" : "tasks") hidden ·")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("View Snoozed", action: onViewSnoozed)
                        .font(.caption.weight(.medium))
                        .buttonStyle(.link)
                }
                .padding(.top, 4)
            }

            if skippedCount > 0 {
                HStack(spacing: 6) {
                    Text("\(skippedCount) skipped \(skippedCount == 1 ? "task" : "tasks") hidden this session ·")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Show Skipped", action: onShowSkipped)
                        .font(.caption.weight(.medium))
                        .buttonStyle(.link)
                }
                .padding(.top, snoozedCount > 0 ? 0 : 4)
            }
        }
        .padding(32)
        .frame(maxWidth: Theme.cardMaxWidth)
        .accessibilityIdentifier(UIAccessibilityID.inboxZeroRoot)
    }
}
