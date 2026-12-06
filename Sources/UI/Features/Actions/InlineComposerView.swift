public import SwiftUI
public import Domain

/// Screen 9: Inline Comment & PR Review Composer (`docs/design.md`), preserving draft text across `.failed`.
public struct InlineComposerView: View {
    private let state: InlineComposerState
    private let actionState: ActionState
    private let onModeChange: (InlineComposerMode) -> Void
    private let onDraftChange: (String) -> Void
    private let onSubmit: () -> Void
    private let onCancel: () -> Void

    public init(
        state: InlineComposerState,
        actionState: ActionState,
        onModeChange: @escaping (InlineComposerMode) -> Void,
        onDraftChange: @escaping (String) -> Void,
        onSubmit: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.state = state
        self.actionState = actionState
        self.onModeChange = onModeChange
        self.onDraftChange = onDraftChange
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    private var failureError: ActionErrorDisplay? {
        if case .failed(let error, _) = actionState {
            return error
        }
        return nil
    }

    private var submitButtonPhase: ActionButtonPhase {
        switch actionState {
        case .submitting(let label): .submitting(label)
        case .succeeded: .succeeded
        default: .idle
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(state.headerTitle)
                    .font(Typography.sectionLabel)
                    .foregroundStyle(.secondary)
                    .tracking(0.6)
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close composer")
            }

            if state.isPR {
                Picker(
                    "Review Mode",
                    selection: Binding(get: { state.mode }, set: onModeChange)
                ) {
                    ForEach(InlineComposerMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if let error = failureError {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.blocker)
                    Text(error.message)
                        .font(.caption)
                        .foregroundStyle(Theme.blocker)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.blocker.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Theme.blocker.opacity(0.30), lineWidth: 1)
                )
            }

            TextEditor(text: Binding(get: { state.draftText }, set: onDraftChange))
                .font(.body)
                .frame(minHeight: 88, maxHeight: 160)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Theme.hairline, lineWidth: 1)
                )

            HStack {
                Text("⌘↩ to submit")
                    .font(Typography.metaMono)
                    .foregroundStyle(.tertiary)

                Spacer()

                Button(failureError != nil ? "Discard" : "Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(submitButtonPhase != .idle)

                ActionStateButton(
                    failureError != nil ? "Retry Submit" : submitLabel,
                    systemImage: failureError != nil ? "arrow.clockwise" : nil,
                    phase: submitButtonPhase,
                    isProminent: true,
                    action: onSubmit
                )
                .disabled(!state.canSubmit || submitButtonPhase != .idle)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(16)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private var submitLabel: String {
        switch state.mode {
        case .commentOnly: "Post Comment"
        case .approve: "Approve PR"
        case .requestChanges: "Request Changes"
        }
    }
}
