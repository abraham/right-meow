package import SwiftUI

/// Screen 1: Onboarding & Sign-In (`docs/design.md`).
package struct OnboardingView: View {
    private let onSignIn: () -> Void

    package init(onSignIn: @escaping () -> Void) {
        self.onSignIn = onSignIn
    }

    package var body: some View {
        VStack(spacing: 22) {
            CatMascotView(mood: .curious)

            VStack(spacing: 6) {
                Text("Focus on one GitHub")
                    .font(.title2.weight(.semibold))
                Text("task at a time.")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Permissions requested via GitHub OAuth Device Flow:")
                    .font(.subheadline.weight(.medium))

                scopeRow("repo", "Read/act on issues, PRs, reviews & Copilot")
                scopeRow("notifications", "Read and mark notifications as read")
                scopeRow("read:org", "List organizations for the workspace switcher")
                scopeRow("read:project", "Read project board columns to rank Backlog items lower")

                Divider()
                    .padding(.vertical, 4)

                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.secondary)
                    Text("Tokens are stored locally in macOS Keychain.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .frame(maxWidth: 520, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardCornerRadius)
                    .stroke(Theme.hairline, lineWidth: 1)
            )

            Button(action: onSignIn) {
                HStack(spacing: 8) {
                    Text("Sign in with GitHub")
                    Image(systemName: "arrow.right")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier(UIAccessibilityID.onboardingSignInButton)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(UIAccessibilityID.onboardingRoot)
    }

    private func scopeRow(_ scope: String, _ description: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(scope)
                .font(Typography.metaMono.weight(.semibold))
                .frame(width: 112, alignment: .leading)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
