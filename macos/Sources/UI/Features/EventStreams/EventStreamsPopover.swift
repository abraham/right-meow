import Domain
package import SwiftUI

/// Header toolbar popover listing live GitHub Event Streams and aggregate streaming health.
package struct EventStreamsPopover: View {
    private let snapshot: EventStreamsSnapshot
    private let onOpenURL: (URL) -> Void
    private let onEnableStreaming: () -> Void
    private let onOpenActivityLog: () -> Void

    package init(
        snapshot: EventStreamsSnapshot,
        onOpenURL: @escaping (URL) -> Void,
        onEnableStreaming: @escaping () -> Void,
        onOpenActivityLog: @escaping () -> Void
    ) {
        self.snapshot = snapshot
        self.onOpenURL = onOpenURL
        self.onEnableStreaming = onEnableStreaming
        self.onOpenActivityLog = onOpenActivityLog
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            Divider()

            if snapshot.streams.isEmpty {
                emptyContent
            } else {
                streamsList
            }

            if snapshot.limitReached {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                    Text("GitHub's 100 active subscription limit was reached. Other PRs continue syncing via polling.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }

            Divider()

            footer
        }
        .padding(10)
        .frame(minWidth: 320, maxWidth: 400)
        .accessibilityIdentifier(UIAccessibilityID.eventStreamsPopover)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(headerDotColor)
                .frame(width: 8, height: 8)

            Text(snapshot.statusTitle)
                .font(.callout.weight(.semibold))

            Spacer(minLength: 8)

            if let slotSummary = snapshot.slotSummary {
                Text(slotSummary)
                    .font(Typography.counterMono)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private var streamsList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("ACTIVE STREAMS")
                .font(Typography.sectionLabel)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(snapshot.streams) { stream in
                streamRow(stream)
            }
        }
    }

    private func streamRow(_ stream: ActiveEventStreamSnapshot) -> some View {
        Button {
            onOpenURL(stream.url)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(rowDotColor(for: stream.tone))
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(stream.title)
                            .font(.callout.weight(stream.isFocusedTask ? .semibold : .regular))
                            .lineLimit(1)

                        if stream.isFocusedTask {
                            Text("Focused")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                    }

                    Text("\(stream.referenceLabel) · \(stream.statusText)")
                        .font(.caption2)
                        .foregroundStyle(stream.tone == .error ? Theme.blocker : .secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MacOSRowButtonStyle(isSelected: stream.isFocusedTask, cornerRadius: 8))
        .help(stream.detailTooltip)
        .accessibilityIdentifier(UIAccessibilityID.eventStreamRow(stream.referenceLabel))
    }

    private var emptyContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snapshot.emptyMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if snapshot.canQuickEnable {
                Button("Enable Live Streaming") {
                    onEnableStreaming()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else if let docsURL = snapshot.docsURL {
                Button {
                    onOpenURL(docsURL)
                } label: {
                    Label("Event Streams Documentation", systemImage: "arrow.up.right")
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("Watches top 5 PRs · polling discovers new tasks")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button("Activity Log") {
                onOpenActivityLog()
            }
            .buttonStyle(.link)
            .font(.caption2)
        }
        .padding(.horizontal, 4)
    }

    private var headerDotColor: Color {
        switch snapshot.tone {
        case .live: Theme.success
        case .warning: Theme.warning
        case .idle, .paused, .unavailable: .secondary
        }
    }

    private func rowDotColor(for tone: ActiveEventStreamTone) -> Color {
        switch tone {
        case .connected: Theme.success
        case .warning: Theme.warning
        case .error: Theme.blocker
        case .paused: .secondary
        }
    }
}
