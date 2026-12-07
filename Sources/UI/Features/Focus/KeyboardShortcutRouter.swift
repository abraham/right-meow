package import Domain
package import Foundation

package enum TriageShortcutKey: Equatable, Hashable, Sendable {
    case character(String)
    case rightArrow
    case escape
}

package struct ShortcutRoutingContext: Equatable, Sendable {
    package let isEditingText: Bool
    package let hasOpenOverlayOrComposer: Bool
    package let focusedCard: FocusCardSnapshot?

    package init(
        isEditingText: Bool,
        hasOpenOverlayOrComposer: Bool,
        focusedCard: FocusCardSnapshot?
    ) {
        self.isEditingText = isEditingText
        self.hasOpenOverlayOrComposer = hasOpenOverlayOrComposer
        self.focusedCard = focusedCard
    }
}

package enum TriageShortcutCommand: Equatable, Sendable {
    case openOnGitHub(URL)
    case openComposer(InlineComposerMode)
    case approveWorkflows(TaskCanonicalID)
    case markNotificationDone(TaskCanonicalID)
    case openCopilotDelegation
    case toggleSnoozePopover
    case skipFocusedTask
    case dismissOverlay
}

/// Pure, deterministic keyboard shortcut router implementing `docs/design.md` §2.
/// Automatically suppresses single-key triage shortcuts whenever any text field has focus.
package enum KeyboardShortcutRouter {
    package static func resolve(
        key: TriageShortcutKey,
        hasCommandOrControl: Bool,
        context: ShortcutRoutingContext
    ) -> TriageShortcutCommand? {
        if key == .escape {
            return context.hasOpenOverlayOrComposer ? .dismissOverlay : nil
        }

        // Suppress all single-key triage shortcuts while editing text, inside overlays, or with ⌘/⌃ modifiers.
        guard !hasCommandOrControl, !context.isEditingText, !context.hasOpenOverlayOrComposer else {
            return nil
        }

        switch key {
        case .rightArrow:
            guard context.focusedCard != nil else { return nil }
            return .skipFocusedTask

        case .character(let raw):
            switch raw.lowercased() {
            case "o":
                guard let url = context.focusedCard?.url else { return nil }
                return .openOnGitHub(url)
            case "c":
                guard context.focusedCard != nil else { return nil }
                return .openComposer(.commentOnly)
            case "a":
                guard context.focusedCard?.kind == .pullRequest else { return nil }
                return .openComposer(.approve)
            case "r":
                guard context.focusedCard?.kind == .pullRequest else { return nil }
                return .openComposer(.requestChanges)
            case "w":
                guard let card = context.focusedCard, card.canApproveWorkflows else { return nil }
                return .approveWorkflows(card.id)
            case "m":
                guard let card = context.focusedCard, card.hasUnreadNotification else { return nil }
                return .markNotificationDone(card.id)
            case "d":
                return .openCopilotDelegation
            case "s":
                guard context.focusedCard != nil else { return nil }
                return .toggleSnoozePopover
            default:
                return nil
            }

        case .escape:
            return nil
        }
    }
}
