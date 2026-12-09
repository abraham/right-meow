package import Domain
package import SwiftUI

/// Screen 11: Delegate to Copilot Cloud Agent Sheet (`docs/design.md`).
package struct CopilotDelegationSheet: View {
    private let state: CopilotDelegationSheetState
    private let actionState: ActionState
    private let onUpdate: ((inout CopilotDelegationSheetState) -> Void) -> Void
    private let onSelectRepository: ((String) -> Void)?
    private let onRetryAvailability: () -> Void
    private let onSubmit: () -> Void
    private let onOpenSettingsURL: (URL) -> Void
    private let onDismiss: () -> Void

    package init(
        state: CopilotDelegationSheetState,
        actionState: ActionState,
        onUpdate: @escaping ((inout CopilotDelegationSheetState) -> Void) -> Void,
        onSelectRepository: ((String) -> Void)? = nil,
        onRetryAvailability: @escaping () -> Void = {},
        onSubmit: @escaping () -> Void,
        onOpenSettingsURL: @escaping (URL) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.state = state
        self.actionState = actionState
        self.onUpdate = onUpdate
        self.onSelectRepository = onSelectRepository
        self.onRetryAvailability = onRetryAvailability
        self.onSubmit = onSubmit
        self.onOpenSettingsURL = onOpenSettingsURL
        self.onDismiss = onDismiss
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
            HStack {
                Label("Delegate to Copilot Cloud Agent", systemImage: "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.copilot)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close Copilot delegation sheet")
            }

            Divider()

            switch state.availability {
            case .checking:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking Copilot cloud agent availability for \(state.targetRepository)...")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)

            case .unavailable(let repoFullName, let settingsURL):
                unavailableContent(repoFullName: repoFullName, settingsURL: settingsURL)
                    .accessibilityIdentifier(UIAccessibilityID.copilotSheetUnavailableFallback)

            case .failed(let repoFullName, let message):
                failedAvailabilityContent(repoFullName: repoFullName, message: message)

            case .available:
                availableFormContent
                    .accessibilityIdentifier(UIAccessibilityID.copilotSheetAvailableForm)
            }
        }
        .padding(22)
        .frame(width: 560)
        .accessibilityIdentifier(UIAccessibilityID.copilotSheetRoot)
    }

    private func failedAvailabilityContent(repoFullName: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(Theme.blocker)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn't check Copilot availability for \(repoFullName)")
                        .font(.callout.weight(.semibold))
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.blocker.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Theme.blocker.opacity(0.30), lineWidth: 1)
            )

            HStack {
                Spacer()
                Button("Close", action: onDismiss)
                    .buttonStyle(.bordered)
                Button("Try Again", action: onRetryAvailability)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func unavailableContent(repoFullName: String, settingsURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Copilot cloud agent is not enabled for \(repoFullName)")
                        .font(.callout.weight(.semibold))
                    Text("copilot-swe-agent was not listed in repository suggestedActors.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Theme.warning.opacity(0.30), lineWidth: 1)
            )

            HStack {
                Spacer()
                Button {
                    onOpenSettingsURL(settingsURL)
                } label: {
                    HStack(spacing: 4) {
                        Text("Open Repo Settings")
                        Image(systemName: "arrow.up.right")
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(UIAccessibilityID.copilotSheetOpenSettingsButton)

                Button("Done", action: onDismiss)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var availableFormContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let issueNum = state.issueNumber {
                Picker(
                    "Mode",
                    selection: Binding(
                        get: { state.mode },
                        set: { newMode in onUpdate { $0.mode = newMode } }
                    )
                ) {
                    Text("Assign Issue #\(issueNum)").tag(CopilotDelegationMode.assignIssue(issueNumber: issueNum))
                    Text("Start Standalone Task").tag(CopilotDelegationMode.standaloneTask)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Target repository:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if state.availableRepositories.isEmpty {
                        HStack(spacing: 8) {
                            TextField(
                                "owner/repo",
                                text: Binding(
                                    get: { state.targetRepository },
                                    set: { val in onUpdate { $0.targetRepository = val } }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            if state.isLoadingRepositories {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    } else {
                        Picker(
                            "Target repository",
                            selection: Binding(
                                get: { state.targetRepository },
                                set: { val in
                                    if let onSelectRepository {
                                        onSelectRepository(val)
                                    } else {
                                        onUpdate { $0.targetRepository = val }
                                    }
                                }
                            )
                        ) {
                            ForEach(state.availableRepositories, id: \.self) { repo in
                                Text(repo).tag(repo)
                            }
                        }
                        .labelsHidden()
                    }
                }

                GridRow {
                    Text("Base branch:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker(
                        "Base branch",
                        selection: Binding(
                            get: { state.baseBranch },
                            set: { val in onUpdate { $0.baseBranch = val } }
                        )
                    ) {
                        ForEach(state.availableBranches, id: \.self) { branch in
                            Text(branch).tag(branch)
                        }
                    }
                    .labelsHidden()
                }

                GridRow {
                    Text("Model (optional):")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker(
                        "Model",
                        selection: Binding(
                            get: { state.selectedModel },
                            set: { val in onUpdate { $0.selectedModel = val } }
                        )
                    ) {
                        ForEach(CopilotDelegationSheetState.curatedModels, id: \.self) { model in
                            Text(model.isEmpty ? "Auto (default)" : model).tag(model)
                        }
                    }
                    .labelsHidden()
                }

                GridRow {
                    Text("Custom agent:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker(
                        "Custom agent",
                        selection: Binding(
                            get: { state.customAgent },
                            set: { val in onUpdate { $0.customAgent = val } }
                        )
                    ) {
                        Text("None").tag("")
                        ForEach(state.availableCustomAgents, id: \.self) { agent in
                            Text(agent).tag(agent)
                        }
                    }
                    .labelsHidden()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(state.mode == .standaloneTask ? "Task prompt:" : "Custom instructions (optional):")
                    .font(.callout.weight(.medium))
                TextEditor(
                    text: Binding(
                        get: { state.instructionsOrPrompt },
                        set: { val in onUpdate { $0.instructionsOrPrompt = val } }
                    )
                )
                .font(.body)
                .frame(minHeight: 84, maxHeight: 140)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Theme.hairline, lineWidth: 1)
                )
            }

            Toggle(
                "Confirm: Copilot will open a branch & draft PR in \(state.targetRepository)",
                isOn: Binding(
                    get: { state.isConfirmed },
                    set: { val in onUpdate { $0.isConfirmed = val } }
                )
            )
            .font(.callout)

            if case .failed(let error, _) = actionState {
                HStack(spacing: 8) {
                    Text(error.message)
                        .font(.caption)
                        .foregroundStyle(Theme.blocker)
                    if let actionURL = error.actionURL {
                        Spacer(minLength: 4)
                        Button(error.actionLabel ?? "Open") {
                            onOpenSettingsURL(actionURL)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", action: onDismiss)
                    .buttonStyle(.bordered)
                    .disabled(buttonPhase != .idle)

                ActionStateButton(
                    state.mode == .standaloneTask ? "Start Copilot Task" : "Assign to Copilot",
                    systemImage: "sparkles",
                    phase: buttonPhase,
                    isProminent: true,
                    action: onSubmit
                )
                .disabled(!state.canSubmit || buttonPhase != .idle)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }
}
