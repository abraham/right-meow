package import SwiftUI

package enum Typography {
    package static let cardTitle = Font.title3.weight(.semibold)
    package static let sectionLabel = Font.caption2.weight(.semibold)
    package static let badgeLabel = Font.caption.weight(.medium)
    package static let body = Font.callout
    package static let metaMono = Font.caption.monospaced()
    package static let counterMono = Font.caption.monospacedDigit()
    package static let deviceCode = Font.system(.title2, design: .monospaced).weight(.bold)
}
