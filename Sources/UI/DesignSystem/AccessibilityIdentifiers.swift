/// Stable macOS Accessibility / XCUITest identifiers for core Right Meow surfaces.
public enum UIAccessibilityID {
    public static let startupFailureRoot = "startupFailure.root"
    public static let startupFailureRetryButton = "startupFailure.retryButton"
    public static let actionFailureBanner = "actionFailure.banner"

    public static let onboardingRoot = "onboarding.root"
    public static let onboardingSignInButton = "onboarding.signInButton"

    public static let deviceVerificationRoot = "deviceVerification.root"
    public static let deviceVerificationUserCode = "deviceVerification.userCode"
    public static let deviceVerificationCopyButton = "deviceVerification.copyButton"

    public static let toolbarWorkspaceSwitcher = "toolbar.workspaceSwitcher"
    public static let toolbarRefresh = "toolbar.refresh"
    public static let toolbarActivityLog = "toolbar.activityLog"

    public static let workspaceSwitcherPopover = "workspaceSwitcher.popover"
    public static func workspaceRow(_ scopeTitle: String) -> String {
        "workspaceSwitcher.row.\(scopeTitle)"
    }

    public static let focusCardRoot = "focusCard.root"
    public static let focusCardTitle = "focusCard.title"
    public static let focusCardReasons = "focusCard.reasons"
    public static let focusCardCommentButton = "focusCard.commentButton"
    public static let focusCardApproveButton = "focusCard.approveButton"
    public static let focusCardRequestChangesButton = "focusCard.requestChangesButton"
    public static let focusCardDelegateCopilotButton = "focusCard.delegateCopilotButton"
    public static let focusCardSnoozeButton = "focusCard.snoozeButton"
    public static let focusCardSkipButton = "focusCard.skipButton"

    public static let inboxZeroRoot = "inboxZero.root"
    public static let inboxZeroTitle = "inboxZero.title"

    public static let activitySidebarRoot = "activitySidebar.root"
    public static let activitySidebarCloseButton = "activitySidebar.closeButton"

    public static let inlineComposerRoot = "inlineComposer.root"
    public static let inlineComposerEditor = "inlineComposer.editor"
    public static let inlineComposerErrorBanner = "inlineComposer.errorBanner"
    public static let inlineComposerSubmitButton = "inlineComposer.submitButton"

    public static let copilotSheetRoot = "copilotSheet.root"
    public static let copilotSheetAvailableForm = "copilotSheet.availableForm"
    public static let copilotSheetUnavailableFallback = "copilotSheet.unavailableFallback"
    public static let copilotSheetOpenSettingsButton = "copilotSheet.openSettingsButton"

    public static let snoozePopoverRoot = "snoozePopover.root"
    public static func snoozePreset(_ presetRawValue: String) -> String {
        "snoozePopover.preset.\(presetRawValue)"
    }
}
