public import SwiftUI
public import Domain

public enum Theme {
    public static let blocker = Color(red: 0.90, green: 0.30, blue: 0.28)
    public static let copilot = Color(red: 0.48, green: 0.36, blue: 0.94)
    public static let success = Color(red: 0.18, green: 0.72, blue: 0.44)
    public static let warning = Color(red: 0.90, green: 0.62, blue: 0.16)
    public static let hairline = Color.primary.opacity(0.10)

    public static let cardMaxWidth: CGFloat = 740
    public static let sidebarDefaultWidth: CGFloat = 320
    public static let cardCornerRadius: CGFloat = 14
    public static let badgeCornerRadius: CGFloat = 8
    public static let bannerCornerRadius: CGFloat = 10

    public static func accent(for severity: ReasonSeverity) -> Color {
        switch severity {
        case .critical: blocker
        case .high: copilot
        case .normal: Color.accentColor
        case .info: Color.secondary
        }
    }
}
