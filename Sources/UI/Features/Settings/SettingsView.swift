public import SwiftUI
public import Domain

/// Screen 14: Standard macOS tabbed Settings window (`⌘,`, `docs/design.md`).
public struct SettingsView: View {
    private let store: AppUIStore

    public init(store: AppUIStore) {
        self.store = store
    }

    public var body: some View {
        TabView {
            accountTab
                .tabItem { Label("Account", systemImage: "person.crop.circle") }

            rankingTab
                .tabItem { Label("Ranking", systemImage: "line.3.horizontal.decrease.circle") }

            snoozedTab
                .tabItem { Label("Snoozed", systemImage: "clock") }

            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
        }
        .padding(20)
        .frame(width: 580, height: 440)
    }

    // MARK: - Account Tab

    private var accountTab: some View {
        Form {
            Section("GitHub Session") {
                switch store.snapshot.auth {
                case .signedIn(let user):
                    LabeledContent("Signed in as", value: "@\(user.login)")
                    if let name = user.displayName, !name.isEmpty {
                        LabeledContent("Name", value: name)
                    }
                    LabeledContent("Workspaces", value: "\(store.snapshot.workspaces.count)")
                case .reauthenticationRequired(let user, _):
                    LabeledContent("Session expired", value: "@\(user.login)")
                default:
                    Text("Not signed in.")
                        .foregroundStyle(.secondary)
                }
            }

            if !store.snapshot.workspaces.isEmpty {
                Section("Organizations & SSO") {
                    ForEach(store.snapshot.workspaces) { ws in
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
                Text("Clearing cache removes cached GitHub API data and artifacts while keeping your snoozes and preferences.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Ranking Tab

    private var rankingTab: some View {
        let policy = store.snapshot.preferences.rankingPolicy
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
    }

    // MARK: - General Tab

    private var generalTab: some View {
        let prefs = store.snapshot.preferences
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
        }
        .formStyle(.grouped)
    }
}
