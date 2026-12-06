public import SwiftUI
public import Domain

/// Screens 3a, 3b, 3c: Focus Task Card for PR blockers/reviews, Copilot cloud agent sessions, and Issues/mentions.
public struct FocusCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let card: FocusCardSnapshot
    private let onOpenOnGitHub: (URL) -> Void
    private let onSkip: () -> Void

    public init(
        card: FocusCardSnapshot,
        onOpenOnGitHub: @escaping (URL) -> Void,
        onSkip: @escaping () -> Void
    ) {
        self.card = card
        self.onOpenOnGitHub = onOpenOnGitHub
        self.onSkip = onSkip
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            metaHeaderRow
            titleSection
            if !card.reasons.isEmpty {
                reasonsSection
            }
            if !card.contextBullets.isEmpty || card.markdownSnippet != nil {
                contextSection
            }
            Divider()
            actionBar
        }
        .padding(24)
        .frame(maxWidth: Theme.cardMaxWidth, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardCornerRadius)
                .stroke(borderTint, lineWidth: 1)
        )
    }

    private var borderTint: Color {
        if card.copilotState == .waitingForUser {
            return Theme.copilot.opacity(0.45)
        }
        if card.reasons.contains(where: { $0.severity == .critical }) {
            return Theme.blocker.opacity(0.35)
        }
        return Theme.hairline
    }

    private var metaHeaderRow: some View {
        HStack(spacing: 8) {
            if let avatar = card.authorAvatar {
                Image(decorative: avatar.cgImage, scale: 2.0)
                    .resizable()
                    .frame(width: 20, height: 20)
                    .clipShape(Circle())
            }

            if card.copilotState != nil {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.copilot)
                    .symbolEffect(.pulse, isActive: !reduceMotion && card.copilotState == .waitingForUser)
            }

            Text("\(card.kindLabel) · \(card.repositoryFullName)")
                .font(Typography.metaMono.weight(.medium))
                .foregroundStyle(card.copilotState != nil ? Theme.copilot : .secondary)

            if card.isDraft {
                Text("DRAFT")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                    .foregroundStyle(.secondary)
            }

            if !card.relativeUpdatedText.isEmpty {
                Text("· \(card.relativeUpdatedText)")
                    .font(Typography.counterMono)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            Button {
                onOpenOnGitHub(card.url)
            } label: {
                HStack(spacing: 4) {
                    Text("Open on GH")
                    Image(systemName: "arrow.up.right")
                }
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var titleSection: some View {
        Text(card.title)
            .font(Typography.cardTitle)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var reasonsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("WHY THIS IS NEXT")
                .font(Typography.sectionLabel)
                .foregroundStyle(.secondary)
                .tracking(0.6)

            HStack(spacing: 8) {
                ForEach(card.reasons, id: \.signalID) { reason in
                    reasonBadge(reason)
                }
            }
        }
    }

    private func reasonBadge(_ reason: RankingReason) -> some View {
        let color = Theme.accent(for: reason.severity)
        return HStack(spacing: 5) {
            Image(systemName: symbolName(for: reason))
                .font(.caption2.weight(.semibold))
            Text(reason.badgeText)
                .font(Typography.badgeLabel)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.badgeCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.badgeCornerRadius)
                .stroke(color.opacity(0.28), lineWidth: 1)
        )
    }

    private func symbolName(for reason: RankingReason) -> String {
        if reason.signalID.hasPrefix("copilot.") { return "sparkles" }
        if reason.signalID.contains("merge_conflict") { return "exclamationmark.triangle.fill" }
        if reason.signalID.contains("ci_failing") { return "xmark.octagon.fill" }
        if reason.signalID.contains("changes_requested") { return "pencil.circle.fill" }
        if reason.signalID.contains("ready_to_merge") { return "checkmark.seal.fill" }
        if reason.signalID.contains("review_requested") { return "eye.fill" }
        if reason.signalID.contains("mention") { return "at" }
        return "circle.fill"
    }

    private var contextSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.kind == .copilotSession ? "SESSION STATUS" : "CONTEXT")
                .font(Typography.sectionLabel)
                .foregroundStyle(.secondary)
                .tracking(0.6)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(card.contextBullets) { bullet in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: bullet.symbolName)
                            .font(.caption)
                            .foregroundStyle(bullet.tone == .critical ? Theme.blocker : .secondary)
                            .frame(width: 14)

                        if let markdown = bullet.markdownText {
                            Text(markdown)
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        } else {
                            Text(bullet.plainText)
                                .font(.callout)
                                .foregroundStyle(bullet.tone == .critical ? Theme.blocker : .secondary)
                                .lineLimit(2)
                        }
                    }
                }

                if let snippet = card.markdownSnippet {
                    Text(snippet)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .padding(.top, 2)
                }
            }
        }
    }

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ACTIONS")
                .font(Typography.sectionLabel)
                .foregroundStyle(.secondary)
                .tracking(0.6)

            HStack(spacing: 8) {
                Button("Comment") {}
                    .buttonStyle(.bordered)
                    .disabled(true)

                if card.kind == .pullRequest {
                    Button("Approve") {}
                        .buttonStyle(.bordered)
                        .disabled(true)
                    Button("Request Changes") {}
                        .buttonStyle(.bordered)
                        .disabled(true)
                    Button(card.isOpen ? "Close PR" : "Reopen PR") {}
                        .buttonStyle(.bordered)
                        .disabled(true)
                } else if card.kind == .issue {
                    Button(card.isOpen ? "Close Issue" : "Reopen Issue") {}
                        .buttonStyle(.bordered)
                        .disabled(true)
                    Button("Assign to Copilot") {}
                        .buttonStyle(.bordered)
                        .disabled(true)
                }

                Spacer(minLength: 8)

                Button {
                    onSkip()
                } label: {
                    HStack(spacing: 4) {
                        Text("Skip")
                        Image(systemName: "arrow.right")
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
