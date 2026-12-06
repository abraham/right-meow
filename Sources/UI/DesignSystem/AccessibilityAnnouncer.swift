public import AppKit

/// Posts polite VoiceOver announcements on macOS when focus advances or async actions fail/succeed.
@MainActor
public enum AccessibilityAnnouncer {
    public static func announce(_ message: String) {
        guard !message.isEmpty, let app = NSApp else { return }
        let userInfo: [NSAccessibility.NotificationUserInfoKey: Any] = [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ]
        NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: userInfo
        )
    }
}
