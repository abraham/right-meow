import AppKit
package import SwiftUI

/// Why the app couldn't start, in plain language, plus the folder holding the data that failed to open.
package struct StartupFailureDisplay: Equatable, Sendable {
    package let title: String
    package let message: String
    package let technicalDetail: String
    package let dataFolderURL: URL?

    package init(title: String, message: String, technicalDetail: String, dataFolderURL: URL?) {
        self.title = title
        self.message = message
        self.technicalDetail = technicalDetail
        self.dataFolderURL = dataFolderURL
    }
}

/// Full-window recovery screen shown when local storage can't be opened. The app never runs on
/// throwaway in-memory storage, so nothing the user does here can be silently lost.
package struct StartupFailureView: View {
    private let failure: StartupFailureDisplay
    private let isRetrying: Bool
    private let onRetry: () -> Void

    package init(failure: StartupFailureDisplay, isRetrying: Bool, onRetry: @escaping () -> Void) {
        self.failure = failure
        self.isRetrying = isRetrying
        self.onRetry = onRetry
    }

    package var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 36))
                .foregroundStyle(Theme.blocker)
                .accessibilityHidden(true)

            Text(failure.title)
                .font(Typography.cardTitle)
                .multilineTextAlignment(.center)

            Text(failure.message)
                .font(Typography.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            DisclosureGroup("Details") {
                Text(failure.technicalDetail)
                    .font(Typography.metaMono)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
            .frame(maxWidth: 480)

            HStack(spacing: 10) {
                Button(action: onRetry) {
                    if isRetrying {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Try Again")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isRetrying)
                .accessibilityIdentifier(UIAccessibilityID.startupFailureRetryButton)

                if let folder = failure.dataFolderURL {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                    .buttonStyle(.bordered)
                }

                Button("Quit Right Meow") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: Theme.cardMaxWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(UIAccessibilityID.startupFailureRoot)
        .onAppear {
            AccessibilityAnnouncer.announce("\(failure.title). \(failure.message)")
        }
    }
}
