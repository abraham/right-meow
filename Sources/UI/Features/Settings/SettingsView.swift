import Domain
package import SwiftUI

/// Screen 14: Standard macOS tabbed Settings window (`⌘,`, `docs/design.md`).
package struct SettingsView: View {
    private let store: AppUIStore

    package init(store: AppUIStore) {
        self.store = store
    }

    package var body: some View {
        TabView {
            Tab("Account", systemImage: "person.crop.circle") {
                accountTab
            }

            Tab("Ranking", systemImage: "line.3.horizontal.decrease.circle") {
                rankingTab
            }

            Tab("Signals", systemImage: "slider.horizontal.3") {
                signalsTab
            }

            Tab("Snoozed", systemImage: "clock") {
                snoozedTab
            }

            Tab("General", systemImage: "gearshape") {
                generalTab
            }
        }
        .frame(width: 620, height: 500)
    }

    // MARK: - Account Tab

    private var accountTab: some View {
        Form {
            Section("GitHub Session") {
                switch store.auth {
                case .signedIn(let user):
                    LabeledContent("Signed in as", value: "@\(user.login)")
                    if let name = user.displayName, !name.isEmpty {
                        LabeledContent("Name", value: name)
                    }
                    LabeledContent("Workspaces", value: "\(store.workspaces.count)")
                case .reauthenticationRequired(let user, _):
                    LabeledContent("Session expired", value: "@\(user.login)")
                default:
                    Text("Not signed in.")
                        .foregroundStyle(.secondary)
                }
            }

            if !store.workspaces.isEmpty {
                Section("Organizations & SSO") {
                    ForEach(store.workspaces) { ws in
                        HStack {
                            Text(ws.scope.displayTitle)
                            Spacer()
                            if ws.ssoStatus == .ssoRequired {
                                Label("SSO Required", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(Theme.warning)
                            } else {
                                Text("Connected")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("Local Data") {
                HStack {
                    Button("Clear Local Cache") {
                        store.send(.clearLocalCache)
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("Sign Out", role: .destructive) {
                        store.send(.signOut)
                    }
                    .buttonStyle(.bordered)
                }
                Text(
                    "Clearing cache removes cached GitHub API data and artifacts while keeping your snoozes and preferences."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                failureNotice
            }
        }
        .formStyle(.grouped)
    }

    /// Failed Settings actions (sign out, clear cache, wake all) would otherwise only show in the main window.
    @ViewBuilder
    private var failureNotice: some View {
        if let failure = store.unhandledActionFailure {
            Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Theme.blocker)
                .textSelection(.enabled)
        }
    }

    // MARK: - Ranking Tab

    private var rankingTab: some View {
        let policy = store.preferences.rankingPolicy
        return Form {
            Section("Ranking Preset") {
                Picker(
                    "Preset",
                    selection: Binding(
                        get: { policy.preset },
                        set: { newPreset in
                            var updated = policy
                            updated.preset = newPreset
                            store.send(.updateRankingPolicy(updated))
                        }
                    )
                ) {
                    Text("Balanced").tag(RankingPreset.balanced)
                    Text("Unblock Team").tag(RankingPreset.unblockTeam)
                    Text("Ship My PRs").tag(RankingPreset.shipMyPRs)
                    Text("Inbox Triage").tag(RankingPreset.inboxTriage)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Section("Rule Signals") {
                Toggle(
                    "Prioritize PR merge conflicts & failing CI checks",
                    isOn: Binding(
                        get: { policy.prioritizePRBlockers },
                        set: { val in
                            var updated = policy
                            updated.prioritizePRBlockers = val
                            store.send(.updateRankingPolicy(updated))
                        }
                    )
                )
                Toggle(
                    "Prioritize Copilot sessions waiting for user / ready to review",
                    isOn: Binding(
                        get: { policy.prioritizeCopilotSessions },
                        set: { val in
                            var updated = policy
                            updated.prioritizeCopilotSessions = val
                            store.send(.updateRankingPolicy(updated))
                        }
                    )
                )
                Toggle(
                    "Boost direct @mentions and review requests",
                    isOn: Binding(
                        get: { policy.boostMentionsAndReviews },
                        set: { val in
                            var updated = policy
                            updated.boostMentionsAndReviews = val
                            store.send(.updateRankingPolicy(updated))
                        }
                    )
                )
                Toggle(
                    "Include draft PRs (damped when no blockers exist)",
                    isOn: Binding(
                        get: { policy.includeDraftPRs },
                        set: { val in
                            var updated = policy
                            updated.includeDraftPRs = val
                            store.send(.updateRankingPolicy(updated))
                        }
                    )
                )
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Signals Tab

    private var signalsTab: some View {
        let policy = store.preferences.rankingPolicy
        return Form {
            Section {
                HStack(alignment: .center, spacing: 12) {
                    Text(
                        "Adjust each ranking signal's priority multiplier between 0.1× and 2.0× (1.0× is default). Changes re-rank your queue immediately."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Reset All") {
                        var updated = policy
                        updated.signalMultipliers.removeAll()
                        store.send(.updateRankingPolicy(updated))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!policy.hasCustomSignalMultipliers)
                    .accessibilityIdentifier(UIAccessibilityID.settingsSignalsResetButton)
                }
            }

            ForEach(RankingSignalGroup.allCases, id: \.self) { group in
                let signals = RankingPolicy.allSignals.filter { $0.group == group }
                if !signals.isEmpty {
                    Section(group.rawValue) {
                        ForEach(signals) { signal in
                            signalWeightRow(signal: signal, policy: policy)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func signalWeightRow(signal: RankingSignalDefinition, policy: RankingPolicy) -> some View {
        let multiplier = policy.multiplier(for: signal.id)
        let isCustomized = abs(multiplier - RankingPolicy.defaultSignalMultiplier) >= 0.001
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(signal.title)
                        .font(.callout.weight(.medium))
                    Text(signal.baseWeightLabel)
                        .font(Typography.counterMono)
                        .foregroundStyle(.tertiary)
                }
                Text(signal.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Text(Self.formatMultiplier(multiplier))
                    .font(Typography.counterMono)
                    .foregroundStyle(isCustomized ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .frame(minWidth: 38, alignment: .trailing)

                Stepper(
                    signal.title,
                    value: Binding(
                        get: { policy.multiplier(for: signal.id) },
                        set: { newValue in
                            var updated = policy
                            updated.setMultiplier(newValue, for: signal.id)
                            store.send(.updateRankingPolicy(updated))
                        }
                    ),
                    in: RankingPolicy.minSignalMultiplier...RankingPolicy.maxSignalMultiplier,
                    step: RankingPolicy.signalMultiplierStep
                )
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("\(signal.title) priority multiplier")
                .accessibilityValue(Self.formatMultiplier(multiplier))
                .accessibilityIdentifier(UIAccessibilityID.settingsSignalStepper(signal.id))
            }
        }
        .padding(.vertical, 2)
    }

    private static func formatMultiplier(_ value: Double) -> String {
        String(format: "%.1f×", RankingPolicy.clampedSignalMultiplier(value))
    }

    // MARK: - Snoozed Tab

    private var snoozedTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Snoozed Tasks (\(store.snoozedItems.count))")
                    .font(.headline)
                Spacer()
                if !store.snoozedItems.isEmpty {
                    Button("Wake All") {
                        store.send(.unsnoozeAll)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            failureNotice

            if store.snoozedItems.isEmpty {
                Spacer()
                Text("No tasks are currently snoozed.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List(store.snoozedItems) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text("\(item.scopeTitle) · wakes in \(item.remainingText)")
                                .font(Typography.counterMono)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Wake Now") {
                            store.send(.unsnoozeTask(item.id))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(20)
    }

    // MARK: - General Tab

    private var generalTab: some View {
        let prefs = store.preferences
        return Form {
            Section("Sync & Motion") {
                Picker(
                    "Background refresh interval",
                    selection: Binding(
                        get: { Int(prefs.autoRefreshSeconds) },
                        set: { seconds in
                            var updated = prefs
                            updated.autoRefreshSeconds = TimeInterval(seconds)
                            store.send(.updatePreferences(updated))
                        }
                    )
                ) {
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                }

                Toggle(
                    "Stream live PR events (GitHub Preview)",
                    isOn: Binding(
                        get: { prefs.liveEventStreamingEnabled },
                        set: { val in
                            var updated = prefs
                            updated.liveEventStreamingEnabled = val
                            store.send(.updatePreferences(updated))
                        }
                    )
                )
                LabeledContent("Event Streams status", value: store.eventStreams.statusTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(
                    "Watches up to 5 open pull requests in the active workspace for reviews, checks, conflicts, and state changes over SSE."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Toggle(
                    "Expressive snappy animations (~150–190 ms springs)",
                    isOn: Binding(
                        get: { prefs.animationsEnabled },
                        set: { val in
                            var updated = prefs
                            updated.animationsEnabled = val
                            store.send(.updatePreferences(updated))
                        }
                    )
                )
                Text("Automatically respects macOS System Settings › Accessibility › Reduce Motion.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("AI Framework Privacy (Fast-Follow)") {
                Toggle(
                    "Allow on-device Apple Foundation Models (zero network)",
                    isOn: Binding(
                        get: { prefs.aiPrivacy.onDeviceEnabled },
                        set: { val in
                            var updated = prefs
                            updated.aiPrivacy.onDeviceEnabled = val
                            store.send(.updatePreferences(updated))
                        }
                    )
                )
                Toggle(
                    "Allow remote Copilot SDK runtime (opt-in)",
                    isOn: Binding(
                        get: { prefs.aiPrivacy.remoteCopilotSDKEnabled },
                        set: { val in
                            var updated = prefs
                            updated.aiPrivacy.remoteCopilotSDKEnabled = val
                            store.send(.updatePreferences(updated))
                        }
                    )
                )
                Toggle(
                    "Allow private repository metadata in remote AI requests",
                    isOn: Binding(
                        get: { prefs.aiPrivacy.allowPrivateRepositories },
                        set: { val in
                            var updated = prefs
                            updated.aiPrivacy.allowPrivateRepositories = val
                            store.send(.updatePreferences(updated))
                        }
                    )
                )
                .disabled(!prefs.aiPrivacy.remoteCopilotSDKEnabled)
            }

            Section("Keyboard Shortcuts") {
                shortcutRow("Switch workspace", keys: "⌘K")
                shortcutRow("Refresh workspace", keys: "⌘R")
                shortcutRow("Toggle Activity Log", keys: "⌘L")
                shortcutRow("Open focused task on GitHub", keys: "O")
                shortcutRow("Comment / Approve / Request Changes", keys: "C / A / R")
                shortcutRow("Approve pending workflows", keys: "W")
                shortcutRow("Mark notification read", keys: "M")
                shortcutRow("Delegate to Copilot", keys: "D")
                shortcutRow("Snooze or skip task", keys: "S / →")
                shortcutRow("Submit composer or confirm sheet", keys: "⌘↩")
            }
        }
        .formStyle(.grouped)
    }

    private func shortcutRow(_ title: String, keys: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            KeycapHint(keys)
        }
    }
}
