package import SwiftUI

private struct AnimationsEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    /// Reflects `AppPreferences.animationsEnabled`; combined with `accessibilityReduceMotion` across views.
    package var animationsEnabled: Bool {
        get { self[AnimationsEnabledKey.self] }
        set { self[AnimationsEnabledKey.self] = newValue }
    }
}

package enum Motion {
    package static let snap = Animation.spring(duration: 0.14, bounce: 0.16)
    package static let cardSwap = Animation.spring(duration: 0.18, bounce: 0.12)
    package static let drawer = Animation.spring(duration: 0.19, bounce: 0.08)
    package static let stateCrossfade = Animation.easeOut(duration: 0.13)
    package static let flourish = Animation.spring(duration: 0.24, bounce: 0.28)
    package static let reduced = Animation.easeOut(duration: 0.10)

    package static func isReduced(systemReduceMotion: Bool, animationsEnabled: Bool) -> Bool {
        systemReduceMotion || !animationsEnabled
    }

    package static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : animation
    }

    package static func cardTransition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .scale(scale: 0.98).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .scale(scale: 0.97)).combined(with: .opacity)
        )
    }

    package static func drawerTransition(edge: Edge = .trailing, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: edge).combined(with: .opacity)
    }

    package static func bannerTransition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: .top).combined(with: .opacity)
    }
}
