public import SwiftUI
import Domain

public struct RootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let store: AppUIStore

    public init(store: AppUIStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            switch store.snapshot.auth {
            case .unknown:
                ProgressView("Starting Right Meow...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                onboardingView
            case .verifyingDevice(let challenge, let pollStatus):
                deviceVerificationView(challenge: challenge, pollStatus: pollStatus)
            case .reauthenticationRequired(let previousUser, let reason):
                reauthenticationView(previousUser: previousUser, reason: reason)
            case .signedIn:
                authenticatedShell
            }
        }
        .frame(minWidth: 700, minHeight: 540)
    }

    private var onboardingView: some View {
        VStack(spacing: 22) {
            CatMascotView(mood: .curious)
            Text("Focus on one GitHub task at a time.")
                .font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 8) {
                Text("Permissions requested via GitHub OAuth Device Flow:")
                    .font(.subheadline.weight(.medium))
                scopeRow("repo", "Read/act on issues, PRs, reviews & Copilot")
                scopeRow("notifications", "Read and mark notifications as read")
                scopeRow("read:org", "List organizations for the workspace switcher")
                Divider()
                    .padding(.vertical, 4)
                Text("Tokens are stored locally in macOS Keychain and never logged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: 520, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

            Button("Sign in with GitHub") {
                store.send(.startDeviceSignIn)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scopeRow(_ scope: String, _ description: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(scope)
                .font(.caption.monospaced().weight(.semibold))
                .frame(width: 110, alignment: .leading)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func deviceVerificationView(challenge: DeviceCodeChallenge, pollStatus: DevicePollStatus) -> some View {
        VStack(spacing: 20) {
            Text("Connect your GitHub account")
                .font(.title2.weight(.semibold))

            VStack(spacing: 8) {
                Text("1. Copy this verification code:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Text(challenge.userCode)
                        .font(.system(.title2, design: .monospaced).weight(.bold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    Button("Copy") {
                        store.send(.copyDeviceCode)
                    }
                    .buttonStyle(.bordered)
                }
            }

            VStack(spacing: 8) {
                Text("2. Authorize in your browser:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Open github.com/login/device") {
                    store.send(.openDeviceVerificationPage)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            switch pollStatus {
            case .waiting:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for GitHub authorization...")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            case .expired:
                VStack(spacing: 8) {
                    Text("Verification code expired.")
                        .foregroundStyle(Theme.warning)
                    Button("Request New Code") {
                        store.send(.startDeviceSignIn)
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .denied:
                VStack(spacing: 8) {
                    Text("GitHub authorization was denied.")
                        .foregroundStyle(Theme.blocker)
                    Button("Try Again") {
                        store.send(.startDeviceSignIn)
                    }
                }
            case .failed(let message):
                VStack(spacing: 8) {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(Theme.blocker)
                    Button("Try Again") {
                        store.send(.startDeviceSignIn)
                    }
                }
            }

            Button("Cancel") {
                store.send(.cancelSignIn)
            }
            .buttonStyle(.borderless)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reauthenticationView(previousUser: AuthenticatedUser, reason: AuthFailureReason) -> some View {
        let explanation: String = switch reason {
        case .tokenExpiredOrRevoked:
            "Your GitHub OAuth session expired or was revoked. Your local snoozes and drafts are preserved."
        case .ssoRequired(let org):
            "SAML SSO authorization is required\(org.map { " for \($0)" } ?? ""). Your local snoozes and drafts are preserved."
        }
        return VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(Theme.warning)
            Text("Re-authenticate @\(previousUser.login)")
                .font(.title2.weight(.semibold))
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            HStack(spacing: 12) {
                Button("Re-authenticate with GitHub") {
                    store.send(.startDeviceSignIn)
                }
                .buttonStyle(.borderedProminent)
                Button("Sign Out") {
                    store.send(.signOut)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var authenticatedShell: some View {
        HStack(spacing: 0) {
            focusStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if store.snapshot.activityLog.isVisible {
                Divider()
                activitySidebar
                    .frame(width: Theme.sidebarDefaultWidth)
                    .transition(Motion.drawerTransition(edge: .trailing, reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.resolve(Motion.drawer, reduceMotion: reduceMotion), value: store.snapshot.activityLog.isVisible)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu(store.snapshot.activeScope?.displayTitle ?? "Workspace") {
                    ForEach(store.snapshot.workspaces) { workspace in
                        Button(workspace.scope.displayTitle) {
                            store.send(.selectWorkspace(workspace.scope))
                        }
                    }
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    store.send(.refreshWorkspace)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh workspace tasks")

                Button {
                    store.send(.toggleSidebar)
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .accessibilityLabel("Toggle Activity Log sidebar")
            }
        }
    }

    private var focusStage: some View {
        AsyncContentView(
            state: store.snapshot.workspaceState,
            initial: {
                FocusCardSkeletonView(statusMessage: "Preparing workspace...")
            },
            loading: { message in
                FocusCardSkeletonView(statusMessage: message ?? "Syncing sources...")
            },
            success: { queue, metadata in
                VStack(spacing: 16) {
                    let warningSignature = metadata.partialWarnings.map(\.id).joined(separator: "|")
                    if !metadata.partialWarnings.isEmpty && store.dismissedWarningSignature != warningSignature {
                        PartialWarningBanner(
                            warnings: metadata.partialWarnings,
                            onDetails: {
                                store.send(.selectActivityFilter(.errors))
                                if !store.snapshot.activityLog.isVisible {
                                    store.send(.toggleSidebar)
                                }
                            },
                            onDismiss: {
                                withAnimation(Motion.resolve(Motion.snap, reduceMotion: reduceMotion)) {
                                    store.dismissWarnings(signature: warningSignature)
                                }
                            }
                        )
                        .transition(Motion.bannerTransition(reduceMotion: reduceMotion))
                    }

                    if let card = queue.focusedCard {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("\(card.kindLabel) · \(card.repositoryFullName)")
                                .font(Typography.metaMono)
                                .foregroundStyle(.secondary)
                            Text(card.title)
                                .font(Typography.cardTitle)
                        }
                        .padding(24)
                        .frame(maxWidth: Theme.cardMaxWidth, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.cardCornerRadius)
                                .stroke(Theme.hairline, lineWidth: 1)
                        )
                        .id(card.id)
                        .transition(Motion.cardTransition(reduceMotion: reduceMotion))
                    } else {
                        VStack(spacing: 14) {
                            CatMascotView(mood: .happy)
                            CompletionBurstView()
                            Text("All caught up in \(queue.scopeTitle)")
                                .font(Typography.cardTitle)
                            Button("Check Again") {
                                store.send(.refreshWorkspace)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(28)
                .animation(Motion.resolve(Motion.cardSwap, reduceMotion: reduceMotion), value: queue.focusedCard?.id)
            },
            failure: { error, _, retry in
                ErrorRecoveryView(
                    error: error,
                    retry: retry,
                    onRetry: { store.send(.refreshWorkspace) },
                    onOpenActivityLog: {
                        store.send(.selectActivityFilter(.errors))
                        if !store.snapshot.activityLog.isVisible {
                            store.send(.toggleSidebar)
                        }
                    }
                )
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var activitySidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Activity Log")
                    .font(.headline)
                Spacer()
                Button("Clear") {
                    store.send(.clearActivityLog)
                }
                .buttonStyle(.borderless)
            }
            .padding([.top, .horizontal], 12)

            if store.snapshot.activityLog.entries.isEmpty {
                Spacer()
                Text("No activity recorded yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List(store.snapshot.activityLog.entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(entry.timestampText) · \(entry.categoryLabel)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(entry.summary)
                            .font(.callout)
                    }
                }
                .listStyle(.plain)
            }
        }
        .background(.regularMaterial)
    }
}
