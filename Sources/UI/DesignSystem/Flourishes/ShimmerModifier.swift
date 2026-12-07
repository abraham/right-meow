package import SwiftUI

/// Lightweight GPU-composited shimmer for loading skeletons; falls back to a calm static surface under Reduce Motion.
package struct ShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private let isActive: Bool

    package init(isActive: Bool = true) {
        self.isActive = isActive
    }

    private var shouldAnimate: Bool {
        isActive && !Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    package func body(content: Content) -> some View {
        if !shouldAnimate {
            content
        } else {
            content
                .overlay {
                    PhaseAnimator([false, true]) { isSweeping in
                        GeometryReader { proxy in
                            let width = max(proxy.size.width, 1)
                            let bandWidth = width * 0.65
                            LinearGradient(
                                colors: [
                                    .clear,
                                    Color.primary.opacity(0.08),
                                    .clear,
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: bandWidth)
                            .offset(x: isSweeping ? width + bandWidth : -bandWidth)
                        }
                        .clipped()
                    } animation: { isSweeping in
                        isSweeping ? .linear(duration: 1.2) : nil
                    }
                    .allowsHitTesting(false)
                }
        }
    }
}

extension View {
    package func shimmer(active: Bool = true) -> some View {
        modifier(ShimmerModifier(isActive: active))
    }
}
