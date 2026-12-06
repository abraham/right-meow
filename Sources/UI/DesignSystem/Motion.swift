public import SwiftUI

public enum Motion {
    public static let snap = Animation.spring(duration: 0.14, bounce: 0.16)
    public static let cardSwap = Animation.spring(duration: 0.18, bounce: 0.12)
    public static let drawer = Animation.spring(duration: 0.19, bounce: 0.08)
    public static let stateCrossfade = Animation.easeOut(duration: 0.13)
    public static let flourish = Animation.spring(duration: 0.24, bounce: 0.28)
    public static let reduced = Animation.easeOut(duration: 0.10)

    public static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : animation
    }
}
