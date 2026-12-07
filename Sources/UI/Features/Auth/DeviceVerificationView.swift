package import Domain
package import SwiftUI

/// Screen 2: OAuth Device Flow Verification (`docs/design.md`).
package struct DeviceVerificationView: View {
    private let challenge: DeviceCodeChallenge
    private let pollStatus: DevicePollStatus
    private let didCopyCode: Bool
    private let browserOpenError: String?
    private let onCopyCode: () -> Void
    private let onOpenBrowser: () -> Void
    private let onRequestNewCode: () -> Void
    private let onCancel: () -> Void

    package init(
        challenge: DeviceCodeChallenge,
        pollStatus: DevicePollStatus,
        didCopyCode: Bool,
        browserOpenError: String? = nil,
        onCopyCode: @escaping () -> Void,
        onOpenBrowser: @escaping () -> Void,
        onRequestNewCode: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.challenge = challenge
        self.pollStatus = pollStatus
        self.didCopyCode = didCopyCode
        self.browserOpenError = browserOpenError
        self.onCopyCode = onCopyCode
        self.onOpenBrowser = onOpenBrowser
        self.onRequestNewCode = onRequestNewCode
        self.onCancel = onCancel
    }

    package var body: some View {
        VStack(spacing: 22) {
            Text("Connect your GitHub account")
                .font(.title2.weight(.semibold))

            if !challenge.deviceCode.isEmpty {
                VStack(spacing: 10) {
                    Text("1. Copy this verification code:")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 12) {
                        Text(challenge.userCode)
                            .font(Typography.deviceCode)
                            .tracking(2)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                            .textSelection(.enabled)
                            .accessibilityIdentifier(UIAccessibilityID.deviceVerificationUserCode)

                        Button(action: onCopyCode) {
                            HStack(spacing: 5) {
                                Image(systemName: didCopyCode ? "checkmark" : "doc.on.doc")
                                Text(didCopyCode ? "Copied" : "Copy")
                            }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier(UIAccessibilityID.deviceVerificationCopyButton)
                    }
                }

                VStack(spacing: 10) {
                    Text("2. Authorize in your browser:")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Button(action: onOpenBrowser) {
                        HStack(spacing: 6) {
                            Text("Open github.com/login/device")
                            Image(systemName: "arrow.up.right")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    if let browserOpenError {
                        Text(browserOpenError)
                            .font(.callout)
                            .foregroundStyle(Theme.blocker)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                            .frame(maxWidth: 440)
                    }
                }
            }

            statusView

            Button("Cancel", action: onCancel)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(UIAccessibilityID.deviceVerificationRoot)
        .onChange(of: browserOpenError) { _, message in
            if let message {
                AccessibilityAnnouncer.announce(message)
            }
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch pollStatus {
        case .waiting:
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                let remaining = max(Int(challenge.expiresAt.timeIntervalSince(context.date)), 0)
                let minutes = remaining / 60
                let seconds = remaining % 60
                let countdown = String(format: "%02d:%02d", minutes, seconds)
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for GitHub authorization... (expires in \(countdown))")
                        .font(Typography.counterMono)
                        .foregroundStyle(.secondary)
                }
            }
        case .expired:
            VStack(spacing: 10) {
                Text("Verification code expired.")
                    .foregroundStyle(Theme.warning)
                Button("Request New Code", action: onRequestNewCode)
                    .buttonStyle(.borderedProminent)
            }
        case .denied:
            VStack(spacing: 10) {
                Text("GitHub authorization was denied.")
                    .foregroundStyle(Theme.blocker)
                Button("Try Again", action: onRequestNewCode)
                    .buttonStyle(.bordered)
            }
        case .failed(let message):
            VStack(spacing: 10) {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(Theme.blocker)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                Button("Try Again", action: onRequestNewCode)
                    .buttonStyle(.bordered)
            }
        }
    }
}

/// Non-destructive mid-session 401 / SAML SSO re-authentication view preserving snoozes & drafts.
package struct ReauthenticationView: View {
    private let previousUser: AuthenticatedUser
    private let reason: AuthFailureReason
    private let onReauthenticate: () -> Void
    private let onSignOut: () -> Void

    package init(
        previousUser: AuthenticatedUser,
        reason: AuthFailureReason,
        onReauthenticate: @escaping () -> Void,
        onSignOut: @escaping () -> Void
    ) {
        self.previousUser = previousUser
        self.reason = reason
        self.onReauthenticate = onReauthenticate
        self.onSignOut = onSignOut
    }

    package var body: some View {
        let explanation: String =
            switch reason {
            case .tokenExpiredOrRevoked:
                "Your GitHub OAuth session expired or was revoked. Your local snoozes and drafts are preserved."
            case .ssoRequired(let org):
                "SAML SSO authorization is required\(org.map { " for \($0)" } ?? ""). Your local snoozes and drafts are preserved."
            }

        VStack(spacing: 16) {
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
                Button("Re-authenticate with GitHub", action: onReauthenticate)
                    .buttonStyle(.borderedProminent)
                Button("Sign Out", action: onSignOut)
                    .buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
