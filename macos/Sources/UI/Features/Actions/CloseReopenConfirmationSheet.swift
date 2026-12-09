package import Domain
package import SwiftUI

/// Screen 10: Consequential Action Confirmation Sheet for Close / Reopen (`docs/design.md`).
package struct CloseReopenConfirmationSheet: View {
    private let state: CloseReopenConfirmationState
    private let actionState: ActionState
    private let onReasonChange: @MainActor (CloseReasonOption) -> Void
    private let onConfirm: @MainActor () -> Void
    private let onCancel: @MainActor () -> Void
    private let onOpenActionURL: (@MainActor (URL) -> Void)?

    package init(
        state: CloseReopenConfirmationState,
        actionState: ActionState,
        onReasonChange: @escaping @MainActor (CloseReasonOption) -> Void,
        onConfirm: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onOpenActionURL: (@MainActor (URL) -> Void)? = nil
    ) {
        self.state = state
        self.actionState = actionState
        self.onReasonChange = onReasonChange
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.onOpenActionURL = onOpenActionURL
    }

    private var buttonPhase: ActionButtonPhase {
        switch actionState {
        case .submitting(let label): .submitting(label)
        case .succeeded: .succeeded
        default: .idle
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(state.heading)
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 4) {
                Text("\"\(state.title)\"")
                    .font(.callout)
                    .lineLimit(2)
                Text("in \(state.repositoryFullName)")
                    .font(Typography.metaMono)
                    .foregroundStyle(.secondary)
            }

            if state.kind == .issue && state.isClosing {
                HStack(spacing: 12) {
                    Text("Reason:")
                        .font(.callout.weight(.medium))
                    Picker(
                        "Close Reason",
                        selection: Binding(
                            get: { state.issueCloseReason },
                            set: { newReason in onReasonChange(newReason) }
                        )
                    ) {
                        ForEach(CloseReasonOption.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    .labelsHidden()
                }
            }

            if case .failed(let error, _) = actionState {
                HStack(spacing: 8) {
                    Text(error.message)
                        .font(.caption)
                        .foregroundStyle(Theme.blocker)
                    if let actionURL = error.actionURL, let onOpenActionURL {
                        Spacer(minLength: 4)
                        Button(error.actionLabel ?? "Open") {
                            onOpenActionURL(actionURL)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .disabled(buttonPhase != .idle)

                ActionStateButton(
                    state.confirmButtonTitle,
                    phase: buttonPhase,
                    isProminent: true,
                    action: onConfirm
                )
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}

/// Non-blocking 5-second toast allowing immediate Undo / Reopen after closing an Issue or PR.
package struct UndoReopenToastView: View {
    private let toast: UndoReopenToastState
    private let onUndoReopen: () -> Void
    private let onDismiss: () -> Void

    package init(
        toast: UndoReopenToastState,
        onUndoReopen: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.toast = toast
        self.onUndoReopen = onUndoReopen
        self.onDismiss = onDismiss
    }

    package var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
            Text(toast.message)
                .font(.callout.weight(.medium))
            Button("Undo / Reopen", action: onUndoReopen)
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss notification")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }
}
