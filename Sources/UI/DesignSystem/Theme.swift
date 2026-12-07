import AppKit
package import Domain
package import SwiftUI

package enum Theme {
    /// Adaptive Coral Red calibrated for >= 4.5:1 text contrast across Light, Dark, and Increased-Contrast modes.
    package static let blocker = adaptiveColor(
        name: "RightMeowBlocker",
        light: (0.78, 0.16, 0.14),
        highContrastLight: (0.66, 0.10, 0.09),
        dark: (1.00, 0.35, 0.32),
        highContrastDark: (1.00, 0.48, 0.45)
    )

    /// Adaptive Electric Indigo/Violet for Copilot cloud agent states.
    package static let copilot = adaptiveColor(
        name: "RightMeowCopilot",
        light: (0.34, 0.22, 0.80),
        highContrastLight: (0.26, 0.14, 0.69),
        dark: (0.62, 0.55, 1.00),
        highContrastDark: (0.73, 0.67, 1.00)
    )

    /// Adaptive Emerald Green for Ready to Merge / Succeeded / Inbox Zero.
    package static let success = adaptiveColor(
        name: "RightMeowSuccess",
        light: (0.07, 0.48, 0.26),
        highContrastLight: (0.04, 0.37, 0.20),
        dark: (0.23, 0.82, 0.48),
        highContrastDark: (0.39, 0.89, 0.60)
    )

    /// Adaptive Warm Amber calibrated for readable Light Mode text contrast as well as Dark Mode pop.
    package static let warning = adaptiveColor(
        name: "RightMeowWarning",
        light: (0.60, 0.36, 0.00),
        highContrastLight: (0.47, 0.27, 0.00),
        dark: (1.00, 0.70, 0.25),
        highContrastDark: (1.00, 0.79, 0.40)
    )

    package static let hairline = Color.primary.opacity(0.10)
    package static let cardBackground = Color(nsColor: .controlBackgroundColor)
    package static let surfaceHover = Color.primary.opacity(0.06)
    package static let surfacePressed = Color.primary.opacity(0.11)

    package static let cardShadowColor = Color(
        nsColor: NSColor(name: NSColor.Name("RightMeowCardShadow")) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor.black.withAlphaComponent(isDark ? 0.32 : 0.09)
        }
    )

    package static let cardMaxWidth: CGFloat = 740
    package static let sidebarDefaultWidth: CGFloat = 320
    package static let sidebarMinWidth: CGFloat = 280
    package static let sidebarMaxWidth: CGFloat = 420
    package static let cardCornerRadius: CGFloat = 12
    package static let badgeCornerRadius: CGFloat = 6
    package static let bannerCornerRadius: CGFloat = 10

    package static func accent(for severity: ReasonSeverity) -> Color {
        switch severity {
        case .critical: blocker
        case .high: copilot
        case .normal: Color.accentColor
        case .info: Color.secondary
        }
    }

    private static func adaptiveColor(
        name: String,
        light: (CGFloat, CGFloat, CGFloat),
        highContrastLight: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat),
        highContrastDark: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(
            nsColor: NSColor(name: NSColor.Name(name)) { appearance in
                let match = appearance.bestMatch(from: [
                    .aqua,
                    .darkAqua,
                    .accessibilityHighContrastAqua,
                    .accessibilityHighContrastDarkAqua,
                ])
                let rgb: (CGFloat, CGFloat, CGFloat) =
                    switch match {
                    case .accessibilityHighContrastDarkAqua: highContrastDark
                    case .darkAqua: dark
                    case .accessibilityHighContrastAqua: highContrastLight
                    default: light
                    }
                return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
            }
        )
    }
}
