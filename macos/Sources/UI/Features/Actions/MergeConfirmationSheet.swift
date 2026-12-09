package import Domain
package import SwiftUI

/// Screen 10b: Merge confirmation (`docs/design.md`). Loads the repo's allowed merge methods, preselects the viewer's
/// default, and merges the head commit shown when the options loaded. A merge can't be undone, so there's no toast.
package struct MergeConfirmationSheet: View {
    private let state: MergeConfirmationState
    private let actionState: ActionState
    private let onMethodChange: @MainActor (MergeMethod) -> Void
    private let onRetryOptions: @MainActor () -> Void
    private let onConfirm: @MainActor () -> Void
    private let onCancel: @MainActor () -> Void
    private let onOpenActionURL: (@MainActor (URL) -> Void)?

    package init(
        state: MergeConfirmationState,
        actionState: ActionState,
        onMethodChange: @escaping @MainActor (MergeMethod) -> Void,
        onRetryOptions: @escaping @MainActor () -> Void,
        onConfirm: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onOpenActionURL: (@MainActor (URL) -> Void)? = nil
    ) {
        self.state = state
        self.actionState = actionState
        self.onMethodChange = onMethodChange
        self.onRetryOptions = onRetryOptions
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

            optionsSection

            Text("Merging can't be undone from Right Meow. The head branch is kept.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if case .failed(let error, _) = actionState {
                HStack(spacing: 8) {
                    Text(error.message)
                        .font(.caption)
                        .foregroundStyle(Theme.blocker)
                        .textSelection(.enabled)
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
                    state.selectedMethod?.confirmButtonTitle ?? "Merge PR",
                    phase: buttonPhase,
                    isProminent: true,
                    action: onConfirm
                )
                .disabled(state.confirmIntent == nil || buttonPhase != .idle)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(22)
        .frame(width: 440)
        .accessibilityIdentifier(UIAccessibilityID.mergeConfirmationRoot)
    }

    @ViewBuilder
    private var optionsSection: some View {
        switch state.availability {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking merge options…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn't load merge options: \(message)")
                    .font(.caption)
                    .foregroundStyle(Theme.blocker)
                    .textSelection(.enabled)
                Button("Try Again", action: onRetryOptions)
                    .buttonStyle(.bordered)
            }
        case .ready:
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Method:")
                    .font(.callout.weight(.medium))
                if state.allowedMethods.count > 1 {
                    Picker(
                        "Merge Method",
                        selection: Binding(
                            get: { state.selectedMethod ?? state.allowedMethods[0] },
                            set: { method in onMethodChange(method) }
                        )
                    ) {
                        ForEach(state.allowedMethods, id: \.self) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                } else if let method = state.selectedMethod {
                    Text(method.displayName)
                        .font(.callout)
                }
            }
        }
    }
}
