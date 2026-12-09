package import SwiftUI

package enum CatMascotMood: Equatable, Sendable {
    case curious
    case happy
}

/// Minimal geometric `/\_/\` cat mark with phase-driven micro-expressions that stay static under Reduce Motion.
package struct CatMascotView: View {
    private enum ExpressionPhase: CaseIterable {
        case idle
        case earTwitch
        case settleBeforeBlink
        case blink

        var earOffset: CGFloat {
            self == .earTwitch ? -1.5 : 0
        }

        var isBlinking: Bool {
            self == .blink
        }

        var transitionAnimation: Animation? {
            switch self {
            case .idle:
                return .linear(duration: 0.01).delay(0.18)
            case .earTwitch:
                return Motion.snap.delay(3.6)
            case .settleBeforeBlink:
                return Motion.snap.delay(0.10)
            case .blink:
                return .linear(duration: 0.01).delay(0.48)
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private let mood: CatMascotMood

    package init(mood: CatMascotMood = .curious) {
        self.mood = mood
    }

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    package var body: some View {
        if effectiveReduceMotion {
            mascotLines(isBlinking: false, earOffset: 0)
        } else {
            PhaseAnimator(ExpressionPhase.allCases) { phase in
                mascotLines(isBlinking: phase.isBlinking, earOffset: phase.earOffset)
            } animation: { phase in
                phase.transitionAnimation
            }
        }
    }

    private func mascotLines(isBlinking: Bool, earOffset: CGFloat) -> some View {
        VStack(spacing: 2) {
            Text("/\\_/\\")
                .offset(y: earOffset)
            Text(eyeLine(isBlinking: isBlinking))
            Text(" > ^ <")
        }
        .font(.system(.title3, design: .monospaced).weight(.medium))
        .foregroundStyle(mood == .happy ? Theme.success : Color.secondary)
        .accessibilityHidden(true)
    }

    private func eyeLine(isBlinking: Bool) -> String {
        if isBlinking {
            return "( -.- )"
        }
        switch mood {
        case .curious: return "( o.o )"
        case .happy: return "( ^.^ )"
        }
    }
}
