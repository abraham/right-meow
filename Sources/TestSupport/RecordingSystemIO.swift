public import Foundation
public import Storage

/// Records opened URLs and copied strings instead of touching `NSWorkspace` or the pasteboard.
public actor RecordingSystemIO: URLOpening, ClipboardCopying {
    public private(set) var openedURLs: [URL] = []
    public private(set) var copiedStrings: [String] = []

    public init() {}

    public func openExternalURL(_ url: URL) async throws {
        openedURLs.append(url)
    }

    public func copyString(_ value: String) async {
        copiedStrings.append(value)
    }
}
