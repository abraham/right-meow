package import SwiftUI
package import Domain

/// Screen 12a: Snooze / Skip Popover (`S`, `docs/design.md`).
package struct SnoozePopoverView: View {
    private let snoozedCount: Int
    private let onSelectPreset: (SnoozePreset) -> Void
    private let onSkipSession: () -> Void
    private let onManageSnoozed: () -> Void

    package init(
        snoozedCount: Int,
        onSelectPreset: @escaping (SnoozePreset) -> Void,
        onSkipSession: @escaping () -> Void,
        onManageSnoozed: @escaping () -> Void
    ) {
        self.snoozedCount = snoozedCount
        self.onSelectPreset = onSelectPreset
        self.onSkipSession = onSkipSession
        self.onManageSnoozed = onManageSnoozed
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SnoozePreset.allCases, id: \.self) { preset in
                popoverButton(preset.title, systemImage: "clock") {
                    onSelectPreset(preset)
                }
                .accessibilityIdentifier(UIAccessibilityID.snoozePreset(preset.rawValue))
            }

            Divider()
                .padding(.vertical, 4)

            popoverButton("Skip for this session", systemImage: "arrow.right") {
                onSkipSession()
            }

            Divider()
                .padding(.vertical, 4)

            popoverButton("Manage snoozed items (\(snoozedCount))...", systemImage: "tray") {
                onManageSnoozed()
            }
        }
        .padding(8)
        .frame(width: 248)
        .accessibilityIdentifier(UIAccessibilityID.snoozePopoverRoot)
    }

    private func popoverButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Text(title)
                    .font(.callout)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MacOSRowButtonStyle(cornerRadius: 6))
    }
}

/// Screen 12b: Manage Locally Snoozed Items Sheet (`docs/design.md`).
package struct ManageSnoozedSheet: View {
    private let items: [SnoozedItemDisplay]
    private let onWakeItem: (TaskCanonicalID) -> Void
    private let onDismiss: () -> Void

    package init(
        items: [SnoozedItemDisplay],
        onWakeItem: @escaping (TaskCanonicalID) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.items = items
        self.onWakeItem = onWakeItem
        self.onDismiss = onDismiss
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Snoozed Tasks")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Done", action: onDismiss)
                    .buttonStyle(.borderedProminent)
            }

            Divider()

            if items.isEmpty {
                VStack(spacing: 8) {
                    Text("No snoozed tasks.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                List(items) { item in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text("\(item.scopeTitle) · wakes in \(item.remainingText)")
                                .font(Typography.counterMono)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Wake Now") {
                            onWakeItem(item.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.plain)
                .frame(minHeight: 180, maxHeight: 320)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
