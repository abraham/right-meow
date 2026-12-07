public import SwiftUI
import AppKit

/// Subtle macOS `<kbd>`-style shortcut keycap badge for action buttons and shortcut references.
public struct KeycapHint: View {
    private let keys: String

    public init(_ keys: String) {
        self.keys = keys
    }

    public var body: some View {
        Text(keys)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .accessibilityHidden(true)
    }
}

/// Native macOS hover & press row button style for popovers and sidebar lists.
/// Uses an AppKit `NSTrackingArea` background so hover highlighting does not trigger SwiftUI body invalidations.
public struct MacOSRowButtonStyle: ButtonStyle {
    private let isSelected: Bool
    private let cornerRadius: CGFloat

    public init(isSelected: Bool = false, cornerRadius: CGFloat = 6) {
        self.isSelected = isSelected
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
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
                    HoverHighlightBackground(cornerRadius: cornerRadius, isActive: !isSelected && !configuration.isPressed)
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// Lightweight AppKit tracking view that paints a subtle macOS hover fill on `mouseEntered`/`mouseExited`.
public struct HoverHighlightBackground: NSViewRepresentable {
    private let cornerRadius: CGFloat
    private let isActive: Bool

    public init(cornerRadius: CGFloat = 6, isActive: Bool = true) {
        self.cornerRadius = cornerRadius
        self.isActive = isActive
    }

    public func makeNSView(context: Context) -> HoverTrackingNSView {
        let view = HoverTrackingNSView()
        view.cornerRadius = cornerRadius
        view.isHighlightEnabled = isActive
        return view
    }

    public func updateNSView(_ nsView: HoverTrackingNSView, context: Context) {
        nsView.cornerRadius = cornerRadius
        nsView.isHighlightEnabled = isActive
    }

    public final class HoverTrackingNSView: NSView {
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

        public override func updateTrackingAreas() {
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

        public override func mouseEntered(with event: NSEvent) {
            isHovered = true
            updateFill()
        }

        public override func mouseExited(with event: NSEvent) {
            isHovered = false
            updateFill()
        }

        public override func viewDidChangeEffectiveAppearance() {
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
