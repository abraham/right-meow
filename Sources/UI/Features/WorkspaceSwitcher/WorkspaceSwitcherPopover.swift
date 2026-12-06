public import SwiftUI
public import Domain

/// Screen 8: Header Bar Workspace Switcher Popover (`⌘K`, `docs/design.md`).
public struct WorkspaceSwitcherPopover: View {
    private let activeScope: WorkspaceScope?
    private let workspaces: [WorkspaceSummary]
    private let onSelect: (WorkspaceScope) -> Void

    public init(
        activeScope: WorkspaceScope?,
        workspaces: [WorkspaceSummary],
        onSelect: @escaping (WorkspaceScope) -> Void
    ) {
        self.activeScope = activeScope
        self.workspaces = workspaces
        self.onSelect = onSelect
    }

    public var body: some View {
        let personal = workspaces.filter {
            if case .personal = $0.scope { return true }
            return false
        }
        let organizations = workspaces.filter {
            if case .organization = $0.scope { return true }
            return false
        }

        VStack(alignment: .leading, spacing: 6) {
            ForEach(personal) { workspace in
                workspaceRow(workspace, subtitle: "Repos owned by @\(workspace.scope.ownerLogin)")
            }

            if !organizations.isEmpty {
                Divider()
                    .padding(.vertical, 4)

                Text("ORGANIZATIONS")
                    .font(Typography.sectionLabel)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)

                ForEach(organizations) { workspace in
                    let subtitle: String? = workspace.ssoStatus == .ssoRequired ? "SSO auth required" : nil
                    workspaceRow(workspace, subtitle: subtitle)
                }
            }
        }
        .padding(10)
        .frame(minWidth: 280, maxWidth: 340)
        .accessibilityIdentifier(UIAccessibilityID.workspaceSwitcherPopover)
    }

    private func workspaceRow(_ workspace: WorkspaceSummary, subtitle: String?) -> some View {
        let isSelected = activeScope == workspace.scope
        return Button {
            onSelect(workspace.scope)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if workspace.ssoStatus == .ssoRequired {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                    } else if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 14)

                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.scope.displayTitle)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(workspace.ssoStatus == .ssoRequired ? Theme.warning : .secondary)
                    }
                }

                Spacer(minLength: 12)

                if workspace.ssoStatus == .ssoRequired {
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                } else {
                    Text("\(workspace.queuedCount)")
                        .font(Typography.counterMono)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(UIAccessibilityID.workspaceRow(workspace.scope.displayTitle))
    }
}
