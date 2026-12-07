package import Foundation
import AppKit

/// Validates that external URLs strictly use `https://` before opening via NSWorkspace.
package struct SystemURLOpener: URLOpening {
    package init() {}

    package func openExternalURL(_ url: URL) async throws {
        guard url.scheme?.lowercased() == "https" else {
            throw SystemIOError.disallowedURLScheme(url.scheme)
        }
        let opened = await MainActor.run {
            NSWorkspace.shared.open(url)
        }
        if !opened {
            throw SystemIOError.openFailed(url)
        }
    }
}

package struct SystemClipboardCopier: ClipboardCopying {
    package init() {}

    package func copyString(_ value: String) async {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
        }
    }
}
