import AppKit
package import SwiftUI

/// Subtle macOS `<kbd>`-style shortcut keycap badge for action buttons and shortcut references.
package struct KeycapHint: View {
    private let keys: String
    private let onProminent: Bool

    package init(_ keys: String, onProminent: Bool = false) {
        self.keys = keys
        self.onProminent = onProminent
    }

    package var body: some View {
        Text(keys)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(onProminent ? AnyShapeStyle(Color.white.opacity(0.9)) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                onProminent ? Color.white.opacity(0.20) : Color.primary.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(onProminent ? Color.white.opacity(0.32) : Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
    }
}

/// Native macOS hover & press row button style for popovers and sidebar lists.
/// Uses an AppKit `NSTrackingArea` background so hover highlighting does not trigger SwiftUI body invalidations.
package struct MacOSRowButtonStyle: ButtonStyle {
    private let isSelected: Bool
    private let cornerRadius: CGFloat

    package init(isSelected: Bool = false, cornerRadius: CGFloat = 6) {
        self.isSelected = isSelected
        self.cornerRadius = cornerRadius
    }

    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                ZStack {
                    if isSelected {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .fill(Color.accentColor.opacity(0.14))
                    } else if configuration.isPressed {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .fill(Theme.surfacePressed)
                    }
                    HoverHighlightBackground(
                        cornerRadius: cornerRadius, isActive: !isSelected && !configuration.isPressed)
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// Lightweight AppKit tracking view that paints a subtle macOS hover fill on `mouseEntered`/`mouseExited`.
package struct HoverHighlightBackground: NSViewRepresentable {
    private let cornerRadius: CGFloat
    private let isActive: Bool

    package init(cornerRadius: CGFloat = 6, isActive: Bool = true) {
        self.cornerRadius = cornerRadius
        self.isActive = isActive
    }

    package func makeNSView(context: Context) -> HoverTrackingNSView {
        let view = HoverTrackingNSView()
        view.cornerRadius = cornerRadius
        view.isHighlightEnabled = isActive
        return view
    }

    package func updateNSView(_ nsView: HoverTrackingNSView, context: Context) {
        nsView.cornerRadius = cornerRadius
        nsView.isHighlightEnabled = isActive
    }

    package final class HoverTrackingNSView: NSView {
        var cornerRadius: CGFloat = 6 {
            didSet { layer?.cornerRadius = cornerRadius }
        }
        var isHighlightEnabled: Bool = true {
            didSet { updateFill() }
        }
        private var isHovered = false
        private var trackingArea: NSTrackingArea?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            wantsLayer = true
            layer?.masksToBounds = true
        }

        package override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        package override func mouseEntered(with event: NSEvent) {
            isHovered = true
            updateFill()
        }

        package override func mouseExited(with event: NSEvent) {
            isHovered = false
            updateFill()
        }

        package override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateFill()
        }

        private func updateFill() {
            layer?.cornerRadius = cornerRadius
            if isHighlightEnabled && isHovered {
                let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                let alpha: CGFloat = isDark ? 0.08 : 0.05
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}
