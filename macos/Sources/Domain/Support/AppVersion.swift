/// Fallback version string used when running outside a packaged `.app` bundle (e.g., `swift run` or tests).
/// Packaged release builds read `CFBundleShortVersionString` from `Info.plist`, injected from the git tag.
package enum AppVersion {
    package static let fallback = "dev"
}
