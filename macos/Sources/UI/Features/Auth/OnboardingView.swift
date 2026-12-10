package import SwiftUI

/// Screen 1: Onboarding & Sign-In (`docs/design.md`).
package struct OnboardingView: View {
    /// Adds the scopes Right Meow needs to the GitHub CLI's token, then copies it without printing it.
    package static let ghTokenCommand =
        "gh auth refresh --scopes repo,notifications,read:org,read:project && gh auth token | pbcopy"
    package static let classicTokenURL = URL(
        string:
            "https://github.com/settings/tokens/new?scopes=repo,notifications,read:org,read:project&description=Right%20Meow"
    )!

    private static let tokenHelpText: AttributedString = {
        let markdown =
            "Requires the [GitHub CLI](https://cli.github.com) (run `gh auth login` first). "
            + "Or [create a classic token](\(classicTokenURL.absoluteString)) with the same scopes."
        return (try? AttributedString(markdown: markdown))
            ?? AttributedString(
                "Requires the GitHub CLI (run gh auth login first), or a classic token with the same scopes.")
    }()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private let tokenSignIn: TokenSignInFormState
    private let didCopyCommand: Bool
    private let tokenSignInError: String?
    private let onSignIn: () -> Void
    private let onToggleAdvanced: () -> Void
    private let onTokenDraftChange: (String) -> Void
    private let onSignInWithToken: (String) -> Void
    private let onCopyText: (String) -> Void
    private let onOpenURL: (URL) -> Void

    package init(
        tokenSignIn: TokenSignInFormState = TokenSignInFormState(),
        didCopyCommand: Bool = false,
        tokenSignInError: String? = nil,
        onSignIn: @escaping () -> Void,
        onToggleAdvanced: @escaping () -> Void = {},
        onTokenDraftChange: @escaping (String) -> Void = { _ in },
        onSignInWithToken: @escaping (String) -> Void = { _ in },
        onCopyText: @escaping (String) -> Void = { _ in },
        onOpenURL: @escaping (URL) -> Void = { _ in }
    ) {
        self.tokenSignIn = tokenSignIn
        self.didCopyCommand = didCopyCommand
        self.tokenSignInError = tokenSignInError
        self.onSignIn = onSignIn
        self.onToggleAdvanced = onToggleAdvanced
        self.onTokenDraftChange = onTokenDraftChange
        self.onSignInWithToken = onSignInWithToken
        self.onCopyText = onCopyText
        self.onOpenURL = onOpenURL
    }

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    private var isVerifying: Bool { tokenSignIn.isVerifying }

    private var trimmedToken: String {
        tokenSignIn.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleTokenError: String? {
        tokenSignIn.didAttempt && !isVerifying ? tokenSignInError : nil
    }

    package var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    content
                        .padding(32)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: tokenSignIn.isExpanded) { _, expanded in
                    guard expanded else { return }
                    withAnimation(Motion.resolve(Motion.drawer, reduceMotion: effectiveReduceMotion)) {
                        proxy.scrollTo(UIAccessibilityID.onboardingTokenPanel, anchor: .bottom)
                    }
                }
            }
        }
        .accessibilityIdentifier(UIAccessibilityID.onboardingRoot)
        .onChange(of: visibleTokenError) { _, message in
            if let message {
                AccessibilityAnnouncer.announce(message)
            }
        }
    }

    private var content: some View {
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
            .disabled(isVerifying)
            .accessibilityIdentifier(UIAccessibilityID.onboardingSignInButton)

            VStack(spacing: 12) {
                Button {
                    withAnimation(Motion.resolve(Motion.drawer, reduceMotion: effectiveReduceMotion)) {
                        onToggleAdvanced()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(tokenSignIn.isExpanded ? 90 : 0))
                        Text("Advanced: Bring your own token")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Advanced: Bring your own token")
                .accessibilityValue(tokenSignIn.isExpanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier(UIAccessibilityID.onboardingAdvancedToggle)

                if tokenSignIn.isExpanded {
                    tokenPanel
                        .transition(Motion.bannerTransition(reduceMotion: effectiveReduceMotion))
                }
            }
        }
    }

    private var tokenPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in with your own GitHub token instead of the OAuth Device Flow.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("Run this in Terminal to copy a GitHub CLI token with the required scopes:")
                    .font(.subheadline.weight(.medium))

                HStack(alignment: .center, spacing: 10) {
                    Text(Self.ghTokenCommand)
                        .font(Typography.metaMono)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Theme.hairline, lineWidth: 1)
                        )
                        .accessibilityIdentifier(UIAccessibilityID.onboardingTokenCommand)

                    Button {
                        onCopyText(Self.ghTokenCommand)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: didCopyCommand ? "checkmark" : "doc.on.doc")
                            Text(didCopyCommand ? "Copied" : "Copy")
                        }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier(UIAccessibilityID.onboardingTokenCommandCopyButton)
                }

                Text(Self.tokenHelpText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(
                        \.openURL,
                        OpenURLAction { url in
                            onOpenURL(url)
                            return .handled
                        })
            }

            HStack(spacing: 10) {
                SecureField(
                    "Paste token",
                    text: Binding(
                        get: { tokenSignIn.draft },
                        set: { onTokenDraftChange($0) }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .disabled(isVerifying)
                .onSubmit(submitToken)
                .accessibilityIdentifier(UIAccessibilityID.onboardingTokenField)

                Button(action: submitToken) {
                    HStack(spacing: 6) {
                        if isVerifying {
                            ProgressView()
                                .controlSize(.small)
                            Text("Verifying...")
                        } else {
                            Text("Sign In")
                        }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(trimmedToken.isEmpty || isVerifying)
                .accessibilityIdentifier(UIAccessibilityID.onboardingTokenSignInButton)
            }

            if let visibleTokenError {
                Text(visibleTokenError)
                    .font(.callout)
                    .foregroundStyle(Theme.blocker)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .padding(18)
        .frame(maxWidth: 520, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardCornerRadius)
                .stroke(Theme.hairline, lineWidth: 1)
        )
        .animation(Motion.resolve(Motion.snap, reduceMotion: effectiveReduceMotion), value: visibleTokenError)
        .id(UIAccessibilityID.onboardingTokenPanel)
    }

    private func submitToken() {
        guard !trimmedToken.isEmpty, !isVerifying else { return }
        onSignInWithToken(trimmedToken)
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
