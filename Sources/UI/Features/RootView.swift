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
            case .signedOut, .verifyingDevice, .reauthenticationRequired:
                onboardingView
            case .signedIn:
                authenticatedShell
            }
        }
        .frame(minWidth: 700, minHeight: 540)
    }

    private var onboardingView: some View {
        VStack(spacing: 20) {
            Text("/\\_/\\\n( o.o )\n > ^ <")
                .font(.system(.title3, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("Focus on one GitHub task at a time.")
                .font(.title2.weight(.semibold))
            Button("Sign in with GitHub") {
                store.send(.startDeviceSignIn)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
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
                    .transition(.move(edge: .trailing).combined(with: .opacity))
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
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Preparing workspace...")
                        .foregroundStyle(.secondary)
                }
            },
            loading: { message in
                VStack(spacing: 12) {
                    ProgressView()
                    Text(message ?? "Syncing sources...")
                        .foregroundStyle(.secondary)
                }
            },
            success: { queue, _ in
                if let card = queue.focusedCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("\(card.kindLabel) · \(card.repositoryFullName)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(card.title)
                            .font(.title3.weight(.semibold))
                    }
                    .padding(24)
                    .frame(maxWidth: Theme.cardMaxWidth, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
                    .padding(28)
                } else {
                    VStack(spacing: 12) {
                        Text("All caught up in \(queue.scopeTitle)")
                            .font(.title3.weight(.semibold))
                        Button("Check Again") {
                            store.send(.refreshWorkspace)
                        }
                    }
                }
            },
            failure: { error, _, retry in
                VStack(spacing: 12) {
                    Text(error.title)
                        .font(.title3.weight(.semibold))
                    Text(error.message)
                        .foregroundStyle(.secondary)
                    Button(retry.label) {
                        store.send(.refreshWorkspace)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(28)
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
