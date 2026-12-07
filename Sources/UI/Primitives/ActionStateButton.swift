package import SwiftUI
import Domain

package enum ActionButtonPhase: Equatable, Sendable {
    case idle
    case submitting(String)
    case succeeded
}

/// Morphing button representing `.idle`, `.submitting`, and `.succeeded` states while blocking double-submit.
package struct ActionStateButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    private let title: String
    private let systemImage: String?
    private let phase: ActionButtonPhase
    private let isProminent: Bool
    private let action: () -> Void

    package init(
        _ title: String,
        systemImage: String? = nil,
        phase: ActionButtonPhase = .idle,
        isProminent: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.phase = phase
        self.isProminent = isProminent
        self.action = action
    }

    package var body: some View {
        Group {
            if isProminent {
                Button(action: triggerIfIdle) { labelContent }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(action: triggerIfIdle) { labelContent }
                    .buttonStyle(.bordered)
            }
        }
        .disabled(phase != .idle)
        .animation(Motion.resolve(Motion.snap, reduceMotion: effectiveReduceMotion), value: phase)
    }

    private func triggerIfIdle() {
        guard phase == .idle else { return }
        action()
    }

    @ViewBuilder
    private var labelContent: some View {
        HStack(spacing: 6) {
            switch phase {
            case .idle:
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
            case .submitting(let label):
                ProgressView()
                    .controlSize(.small)
                Text(label)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.success)
                Text("Done")
            }
        }
    }
}
