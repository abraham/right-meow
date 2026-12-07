public import SwiftUI

private struct AnimationsEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    /// Reflects `AppPreferences.animationsEnabled`; combined with `accessibilityReduceMotion` across views.
    public var animationsEnabled: Bool {
        get { self[AnimationsEnabledKey.self] }
        set { self[AnimationsEnabledKey.self] = newValue }
    }
}

public enum Motion {
    public static let snap = Animation.spring(duration: 0.14, bounce: 0.16)
    public static let cardSwap = Animation.spring(duration: 0.18, bounce: 0.12)
    public static let drawer = Animation.spring(duration: 0.19, bounce: 0.08)
    public static let stateCrossfade = Animation.easeOut(duration: 0.13)
    public static let flourish = Animation.spring(duration: 0.24, bounce: 0.28)
    public static let reduced = Animation.easeOut(duration: 0.10)

    public static func isReduced(systemReduceMotion: Bool, animationsEnabled: Bool) -> Bool {
        systemReduceMotion || !animationsEnabled
    }

    public static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : animation
    }

    public static func cardTransition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .scale(scale: 0.98).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .scale(scale: 0.97)).combined(with: .opacity)
        )
    }

    public static func drawerTransition(edge: Edge = .trailing, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: edge).combined(with: .opacity)
    }

    public static func bannerTransition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: .top).combined(with: .opacity)
    }
}
