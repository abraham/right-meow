public import SwiftUI

public enum CatMascotMood: Equatable, Sendable {
    case curious
    case happy
}

/// Minimal geometric `/\_/\` cat mark with subtle GPU-only micro-expressions that stay static under Reduce Motion.
public struct CatMascotView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.animationsEnabled) private var animationsEnabled

    private let mood: CatMascotMood

    public init(mood: CatMascotMood = .curious) {
        self.mood = mood
    }

    private var effectiveReduceMotion: Bool {
        Motion.isReduced(systemReduceMotion: reduceMotion, animationsEnabled: animationsEnabled)
    }

    public var body: some View {
        if effectiveReduceMotion {
            mascotLines(isBlinking: false, earOffset: 0)
        } else {
            TimelineView(.periodic(from: .now, by: 0.15)) { context in
                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.5)
                let isBlinking = cycle > 4.32
                let earOffset: CGFloat = (cycle < 0.24) ? -1.5 : 0
                mascotLines(isBlinking: isBlinking, earOffset: earOffset)
                    .animation(Motion.snap, value: earOffset)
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
