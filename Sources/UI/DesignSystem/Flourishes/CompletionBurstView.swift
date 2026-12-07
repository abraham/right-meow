package import SwiftUI

/// Brief (~220 ms), non-blocking celebratory radial sparkle burst for task completions & Inbox Zero.
package struct CompletionBurstView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private let color: Color
    private let triggerID: Int

    package init(color: Color = Theme.success, triggerID: Int = 0) {
        self.color = color
        self.triggerID = triggerID
    }

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    package var body: some View {
        if effectiveReduceMotion {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 64, height: 64)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            PhaseAnimator([false, true], trigger: triggerID) { expanded in
                ZStack {
                    ForEach(0..<8, id: \.self) { index in
                        let angle = Double(index) * (.pi / 4.0)
                        Circle()
                            .fill(color)
                            .frame(width: expanded ? 2 : 5, height: expanded ? 2 : 5)
                            .offset(
                                x: expanded ? CGFloat(cos(angle)) * 28 : 0,
                                y: expanded ? CGFloat(sin(angle)) * 28 : 0
                            )
                            .opacity(expanded ? 0 : 0.85)
                    }
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(color)
                        .scaleEffect(expanded ? 1.0 : 0.78)
                }
            } animation: { _ in
                Motion.flourish
            }
            .frame(width: 64, height: 64)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
