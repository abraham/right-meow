public import SwiftUI

/// Lightweight GPU-composited shimmer for loading skeletons; falls back to a calm static surface under Reduce Motion.
public struct ShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private let isActive: Bool

    public init(isActive: Bool = true) {
        self.isActive = isActive
    }

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    public func body(content: Content) -> some View {
        if !isActive || effectiveReduceMotion {
            content
        } else {
            content
                .overlay {
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                        let progress = timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 1.2) / 1.2
                        let phase = -1.0 + progress * 2.2
                        GeometryReader { proxy in
                            let width = max(proxy.size.width, 1)
                            LinearGradient(
                                colors: [
                                    .clear,
                                    Color.primary.opacity(0.08),
                                    .clear,
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: width * 0.65)
                            .offset(x: CGFloat(phase) * width * 1.4)
                        }
                        .clipped()
                    }
                    .allowsHitTesting(false)
                }
        }
    }
}

extension View {
    public func shimmer(active: Bool = true) -> some View {
        modifier(ShimmerModifier(isActive: active))
    }
}
