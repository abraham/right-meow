public import SwiftUI

public enum Typography {
    public static let cardTitle = Font.title3.weight(.semibold)
    public static let sectionLabel = Font.caption2.weight(.semibold)
    public static let badgeLabel = Font.caption.weight(.medium)
    public static let body = Font.callout
    public static let metaMono = Font.caption.monospaced()
    public static let counterMono = Font.caption.monospacedDigit()
    public static let deviceCode = Font.system(.title2, design: .monospaced).weight(.bold)
}
