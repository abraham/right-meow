package import Domain
package import SwiftUI

/// Screen 13: Toggleable right-hand Activity Log Sidebar (`⌘L`, `docs/design.md`).
package struct ActivitySidebarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    private let snapshot: ActivityLogSnapshot
    private let expandedEntryIDs: Set<UUID>
    private let didCopyLog: Bool
    private let onSelectFilter: (ActivityFilter) -> Void
    private let onToggleExpand: (UUID) -> Void
    private let onOpenURL: (URL) -> Void
    private let onCopyLog: () -> Void
    private let onClearLog: () -> Void
    private let onClose: () -> Void

    package init(
        snapshot: ActivityLogSnapshot,
        expandedEntryIDs: Set<UUID> = [],
        didCopyLog: Bool = false,
        onSelectFilter: @escaping (ActivityFilter) -> Void,
        onToggleExpand: @escaping (UUID) -> Void,
        onOpenURL: @escaping (URL) -> Void = { _ in },
        onCopyLog: @escaping () -> Void,
        onClearLog: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.snapshot = snapshot
        self.expandedEntryIDs = expandedEntryIDs
        self.didCopyLog = didCopyLog
        self.onSelectFilter = onSelectFilter
        self.onToggleExpand = onToggleExpand
        self.onOpenURL = onOpenURL
        self.onCopyLog = onCopyLog
        self.onClearLog = onClearLog
        self.onClose = onClose
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()
            filterBar
            Divider()
            entriesContent
            Divider()
            footerBar
        }
        .background(.regularMaterial)
        .accessibilityIdentifier(UIAccessibilityID.activitySidebarRoot)
    }

    private var headerBar: some View {
        HStack {
            Text("Activity Log")
                .font(.headline)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Close Activity Log sidebar")
            .accessibilityIdentifier(UIAccessibilityID.activitySidebarCloseButton)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(ActivityFilter.allCases, id: \.self) { filter in
                let isSelected = snapshot.filter == filter
                Button {
                    onSelectFilter(filter)
                } label: {
                    Text(filterTitle(filter))
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var entriesContent: some View {
        if snapshot.entries.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "list.bullet.rectangle")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(
                    snapshot.filter == .all
                        ? "No activity recorded yet." : "No \(filterTitle(snapshot.filter).lowercased()) entries."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(snapshot.entries) { entry in
                        entryRow(entry)
                        Divider()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func entryRow(_ entry: ActivityEntrySnapshot) -> some View {
        let isExpanded = expandedEntryIDs.contains(entry.id)
        let hasDetails = entry.redactedDetails != nil && !(entry.redactedDetails?.isEmpty ?? true)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(entry.timestampText)
                    .font(Typography.metaMono)
                    .foregroundStyle(.tertiary)

                Image(systemName: outcomeSymbol(entry.outcome))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(outcomeColor(entry.outcome))

                Text(entry.categoryLabel)
                    .font(Typography.metaMono.weight(.semibold))
                    .foregroundStyle(outcomeColor(entry.outcome))

                Spacer(minLength: 4)

                if let latency = entry.latencyText {
                    Text(latency)
                        .font(Typography.metaMono)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(alignment: .top, spacing: 4) {
                Text(entry.summary)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(isExpanded ? nil : 2)
                Spacer(minLength: 4)
                if let url = entry.webURL {
                    Button {
                        onOpenURL(url)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Open on GitHub: \(url.absoluteString)")
                    .accessibilityLabel("Open on GitHub")
                }
                if hasDetails {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                }
            }

            if isExpanded, let details = entry.redactedDetails {
                Text(details)
                    .font(Typography.metaMono)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(HoverHighlightBackground(cornerRadius: 0, isActive: hasDetails))
        .contentShape(Rectangle())
        .onTapGesture {
            guard hasDetails else { return }
            withAnimation(Motion.resolve(Motion.snap, reduceMotion: effectiveReduceMotion)) {
                onToggleExpand(entry.id)
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text("\(snapshot.totalEntryCount) / \(snapshot.maxEntries) entries")
                .font(Typography.counterMono)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())

            Spacer()

            Button(didCopyLog ? "Copied" : "Copy", action: onCopyLog)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(snapshot.entries.isEmpty)

            Button("Clear", action: onClearLog)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(snapshot.totalEntryCount == 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func filterTitle(_ filter: ActivityFilter) -> String {
        switch filter {
        case .all: "All"
        case .api: "API"
        case .actions: "Actions"
        case .errors: "Errors"
        }
    }

    private func outcomeSymbol(_ outcome: ActivityOutcome) -> String {
        switch outcome {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.circle.fill"
        }
    }

    private func outcomeColor(_ outcome: ActivityOutcome) -> Color {
        switch outcome {
        case .ok: Theme.success
        case .warning: Theme.warning
        case .error: Theme.blocker
        }
    }
}
