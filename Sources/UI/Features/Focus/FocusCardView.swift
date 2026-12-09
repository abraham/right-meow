package import Domain
package import SwiftUI

/// Screens 3a, 3b, 3c: Focus Task Card for PR blockers/reviews, Copilot cloud agent sessions, and Issues/mentions.
package struct FocusCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled
    @Environment(\.displayScale) private var displayScale

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    private let card: FocusCardSnapshot
    private let snoozedCount: Int
    private let actionState: ActionState
    private let cardActionState: ActionState
    private let inlineComposer: InlineComposerState?
    private let isSnoozePopoverPresented: Binding<Bool>
    private let isScoreBreakdownPresented: Binding<Bool>
    private let onOpenOnGitHub: (URL) -> Void
    private let onOpenComposer: (InlineComposerMode) -> Void
    private let onComposerModeChange: @MainActor (InlineComposerMode) -> Void
    private let onComposerDraftChange: @MainActor (String) -> Void
    private let onSubmitComposer: @MainActor () -> Void
    private let onCloseComposer: @MainActor () -> Void
    private let onCloseOrReopen: () -> Void
    private let onMerge: () -> Void
    private let onApproveWorkflows: () -> Void
    private let onMarkDone: () -> Void
    private let onDelegateToCopilot: () -> Void
    private let onSnoozePreset: (SnoozePreset) -> Void
    private let onManageSnoozed: () -> Void
    private let onSkip: () -> Void

    package init(
        card: FocusCardSnapshot,
        snoozedCount: Int = 0,
        actionState: ActionState = .idle,
        cardActionState: ActionState = .idle,
        inlineComposer: InlineComposerState? = nil,
        isSnoozePopoverPresented: Binding<Bool> = .constant(false),
        isScoreBreakdownPresented: Binding<Bool> = .constant(false),
        onOpenOnGitHub: @escaping (URL) -> Void,
        onOpenComposer: @escaping (InlineComposerMode) -> Void = { _ in },
        onComposerModeChange: @escaping @MainActor (InlineComposerMode) -> Void = { _ in },
        onComposerDraftChange: @escaping @MainActor (String) -> Void = { _ in },
        onSubmitComposer: @escaping @MainActor () -> Void = {},
        onCloseComposer: @escaping @MainActor () -> Void = {},
        onCloseOrReopen: @escaping () -> Void = {},
        onMerge: @escaping () -> Void = {},
        onApproveWorkflows: @escaping () -> Void = {},
        onMarkDone: @escaping () -> Void = {},
        onDelegateToCopilot: @escaping () -> Void = {},
        onSnoozePreset: @escaping (SnoozePreset) -> Void = { _ in },
        onManageSnoozed: @escaping () -> Void = {},
        onSkip: @escaping () -> Void
    ) {
        self.card = card
        self.snoozedCount = snoozedCount
        self.actionState = actionState
        self.cardActionState = cardActionState
        self.inlineComposer = inlineComposer
        self.isSnoozePopoverPresented = isSnoozePopoverPresented
        self.isScoreBreakdownPresented = isScoreBreakdownPresented
        self.onOpenOnGitHub = onOpenOnGitHub
        self.onOpenComposer = onOpenComposer
        self.onComposerModeChange = onComposerModeChange
        self.onComposerDraftChange = onComposerDraftChange
        self.onSubmitComposer = onSubmitComposer
        self.onCloseComposer = onCloseComposer
        self.onCloseOrReopen = onCloseOrReopen
        self.onMerge = onMerge
        self.onApproveWorkflows = onApproveWorkflows
        self.onMarkDone = onMarkDone
        self.onDelegateToCopilot = onDelegateToCopilot
        self.onSnoozePreset = onSnoozePreset
        self.onManageSnoozed = onManageSnoozed
        self.onSkip = onSkip
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            metaHeaderRow
            VStack(alignment: .leading, spacing: 8) {
                titleSection
                if card.author != nil || card.initiator != nil {
                    peopleSection
                }
            }
            if !card.reasons.isEmpty {
                reasonsSection
            }
            if !card.contextBullets.isEmpty || card.markdownSnippet != nil {
                contextSection
            }
            Divider()
            actionBar

            if let composer = inlineComposer, composer.taskID == card.id {
                InlineComposerView(
                    state: composer,
                    actionState: actionState,
                    onModeChange: onComposerModeChange,
                    onDraftChange: onComposerDraftChange,
                    onSubmit: onSubmitComposer,
                    onCancel: onCloseComposer,
                    onOpenActionURL: onOpenOnGitHub
                )
                .transition(Motion.drawerTransition(edge: .bottom, reduceMotion: effectiveReduceMotion))
            }
        }
        .padding(24)
        .frame(maxWidth: Theme.cardMaxWidth, alignment: .leading)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardCornerRadius)
                .stroke(borderTint, lineWidth: borderLineWidth)
        )
        .shadow(color: Theme.cardShadowColor.opacity(0.6), radius: 2, y: 1)
        .shadow(color: Theme.cardShadowColor, radius: 14, y: 5)
        .accessibilityIdentifier(UIAccessibilityID.focusCardRoot)
        .animation(Motion.resolve(Motion.drawer, reduceMotion: effectiveReduceMotion), value: inlineComposer?.taskID)
    }

    private var borderLineWidth: CGFloat {
        if card.copilotState == .waitingForUser || card.reasons.contains(where: { $0.severity == .critical }) {
            return 1
        }
        return 0.5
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
            if card.copilotState != nil {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.copilot)
                    .symbolEffect(.pulse, isActive: !effectiveReduceMotion && card.copilotState == .waitingForUser)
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
                    KeycapHint("O")
                }
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Open on GitHub (O)")
        }
    }

    private var titleSection: some View {
        Text(card.title)
            .font(Typography.cardTitle)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(UIAccessibilityID.focusCardTitle)
    }

    private var peopleSection: some View {
        FlowLayout(horizontalSpacing: 10, verticalSpacing: 6) {
            if let author = card.author {
                personChip(author)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Author @\(author.login)")
                    .accessibilityIdentifier(UIAccessibilityID.focusCardAuthor)
            }

            if let initiator = card.initiator {
                HStack(spacing: 6) {
                    if card.author != nil {
                        Text("·")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    Text(initiator.roleLabel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    personChip(initiator.person)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(initiator.roleLabel) @\(initiator.person.login)")
                .accessibilityIdentifier(UIAccessibilityID.focusCardInitiator)
            }
        }
    }

    private func personChip(_ person: TaskPersonSnapshot) -> some View {
        HStack(spacing: 5) {
            if let avatar = person.avatar {
                Image(decorative: avatar.cgImage, scale: displayScale)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 18, height: 18)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Theme.hairline, lineWidth: 0.5))
            } else {
                let isCopilot = person.login.lowercased().hasPrefix("copilot-swe-agent")
                Image(systemName: isCopilot ? "sparkles" : "person.crop.circle.fill")
                    .font(.system(size: isCopilot ? 12 : 16))
                    .foregroundStyle(isCopilot ? Theme.copilot : .secondary)
                    .frame(width: 18, height: 18)
            }

            Text("@\(person.login)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
        }
    }

    private var reasonsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("WHY THIS IS NEXT")
                    .font(Typography.sectionLabel)
                    .foregroundStyle(.secondary)
                    .tracking(0.6)

                if let breakdown = card.scoreBreakdown {
                    Button {
                        isScoreBreakdownPresented.wrappedValue.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Show ranking score breakdown")
                    .popover(isPresented: isScoreBreakdownPresented, arrowEdge: .bottom) {
                        scoreBreakdownPopover(breakdown)
                    }
                }
            }

            FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(card.reasons, id: \.signalID) { reason in
                    reasonBadge(reason)
                }
            }
            .accessibilityIdentifier(UIAccessibilityID.focusCardReasons)
        }
    }

    private func scoreBreakdownPopover(_ breakdown: ScoreBreakdownSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Ranking Score")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 16)
                Text(breakdown.finalScoreText)
                    .font(Typography.counterMono.weight(.semibold))
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                ForEach(breakdown.components) { component in
                    HStack(spacing: 12) {
                        Text(component.explanation)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(component.deltaText)
                            .font(Typography.counterMono)
                            .foregroundStyle(component.isPositive ? Theme.success : Theme.blocker)
                    }
                }
            }
        }
        .padding(12)
        .frame(minWidth: 240, maxWidth: 320)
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
        switch reason.signalID {
        case .copilotWaitingForUser, .copilotCompletedReview, .copilotFailed,
            .aiRefinementOnDevice, .aiRefinementRemote:
            "sparkles"
        case .prWorkflowsAwaitingApproval:
            "play.circle.fill"
        case .prAuthoredMergeConflict:
            "exclamationmark.triangle.fill"
        case .prAuthoredCIFailing, .modReviewCIFailing:
            "xmark.octagon.fill"
        case .prAuthoredChangesRequested:
            "pencil.circle.fill"
        case .prAuthoredUnresolvedThreads:
            "text.bubble.fill"
        case .prAuthoredReadyToMerge:
            "checkmark.seal.fill"
        case .prDraftReadyForReview:
            "checkmark.circle.fill"
        case .prReviewRequestedDirect, .prReviewRequestedTeam:
            "eye.fill"
        case .mentionDirect:
            "at"
        case .modEpicSubIssue:
            "list.bullet.indent"
        case .modSecurityOrBounty:
            "shield.lefthalf.filled"
        case .repoOpenPR, .prAuthoredOpen:
            "arrow.triangle.branch"
        case .modSnoozeWoke:
            "bell.badge"
        case .modBlocked:
            "hand.raised.fill"
        case .modParked:
            "pause.circle"
        case .prAssignedOpen, .issueAssigned, .repoOpenIssue,
            .notifUnreadAuthorOrComment, .notifUnreadSubscribed,
            .modSmallPRQuickWin, .modMultiSource,
            .modBotAuthor, .modSelfLastActor, .modDraftPR,
            .timeAdjustment, .secondaryCapAdjustment, .fallbackOpen:
            "circle.fill"
        }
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

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    primaryActionButtons
                    Spacer(minLength: 12)
                    deferralButtons
                }

                VStack(alignment: .leading, spacing: 8) {
                    FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        primaryActionButtons
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        deferralButtons
                    }
                }
            }
        }
    }

    private var isSubmittingCardAction: Bool {
        if case .submitting = cardActionState {
            return true
        }
        return false
    }

    @ViewBuilder
    private var primaryActionButtons: some View {
        Button {
            onOpenComposer(.commentOnly)
        } label: {
            HStack(spacing: 5) {
                Text("Comment")
                KeycapHint("C")
            }
        }
        .buttonStyle(.bordered)
        .help("Post a comment (C)")
        .accessibilityIdentifier(UIAccessibilityID.focusCardCommentButton)

        if card.kind == .pullRequest {
            if card.canApproveWorkflows {
                Button {
                    onApproveWorkflows()
                } label: {
                    HStack(spacing: 5) {
                        if isSubmittingCardAction {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(card.workflowsAwaitingApprovalCount == 1 ? "Approve Workflow" : "Approve Workflows")
                        KeycapHint("W", onProminent: true)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmittingCardAction)
                .help("Approve and run pending workflows (W)")
                .accessibilityIdentifier(UIAccessibilityID.focusCardApproveWorkflowsButton)
            }

            if card.canMerge {
                Button {
                    onMerge()
                } label: {
                    Label("Merge", systemImage: "arrow.triangle.merge")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.success)
                .help("Merge pull request")
                .accessibilityIdentifier(UIAccessibilityID.focusCardMergeButton)
            }

            Button {
                onOpenComposer(.approve)
            } label: {
                HStack(spacing: 5) {
                    Text("Approve")
                    KeycapHint("A")
                }
            }
            .buttonStyle(.bordered)
            .help("Approve pull request (A)")
            .accessibilityIdentifier(UIAccessibilityID.focusCardApproveButton)

            Button {
                onOpenComposer(.requestChanges)
            } label: {
                HStack(spacing: 5) {
                    Text("Request Changes")
                    KeycapHint("R")
                }
            }
            .buttonStyle(.bordered)
            .help("Request changes on pull request (R)")
            .accessibilityIdentifier(UIAccessibilityID.focusCardRequestChangesButton)

            Button(card.isOpen ? "Close PR" : "Reopen PR") {
                onCloseOrReopen()
            }
            .buttonStyle(.bordered)
            .help(card.isOpen ? "Close pull request" : "Reopen pull request")
        } else if card.kind == .issue {
            Button(card.isOpen ? "Close Issue" : "Reopen Issue") {
                onCloseOrReopen()
            }
            .buttonStyle(.bordered)
            .help(card.isOpen ? "Close issue" : "Reopen issue")

            Button {
                onDelegateToCopilot()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                    Text("Assign to Copilot")
                    KeycapHint("D")
                }
            }
            .buttonStyle(.bordered)
            .help("Delegate to Copilot cloud agent (D)")
            .accessibilityIdentifier(UIAccessibilityID.focusCardDelegateCopilotButton)
        }

        if card.hasUnreadNotification {
            Button {
                onMarkDone()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                    Text("Mark Done")
                    KeycapHint("M")
                }
            }
            .buttonStyle(.bordered)
            .help("Mark notification done (M)")
        }
    }

    @ViewBuilder
    private var deferralButtons: some View {
        Button {
            isSnoozePopoverPresented.wrappedValue.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text("Snooze")
                KeycapHint("S")
                Image(systemName: "chevron.down")
                    .font(.caption2)
            }
        }
        .buttonStyle(.bordered)
        .help("Snooze or skip task (S)")
        .accessibilityIdentifier(UIAccessibilityID.focusCardSnoozeButton)
        .popover(isPresented: isSnoozePopoverPresented, arrowEdge: .bottom) {
            SnoozePopoverView(
                snoozedCount: snoozedCount,
                onSelectPreset: { preset in
                    isSnoozePopoverPresented.wrappedValue = false
                    onSnoozePreset(preset)
                },
                onSkipSession: {
                    isSnoozePopoverPresented.wrappedValue = false
                    onSkip()
                },
                onManageSnoozed: {
                    isSnoozePopoverPresented.wrappedValue = false
                    onManageSnoozed()
                }
            )
        }

        Button {
            onSkip()
        } label: {
            HStack(spacing: 4) {
                Text("Skip")
                KeycapHint("→")
            }
        }
        .buttonStyle(.bordered)
        .help("Skip for this session (→)")
        .accessibilityIdentifier(UIAccessibilityID.focusCardSkipButton)
    }
}
