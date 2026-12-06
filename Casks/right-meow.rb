cask "right-meow" do
  version "0.1.0"
  sha256 :no_check # Updated with release SHA-256 by scripts/render-cask.sh on tag release

  url "https://github.com/abraham/right-meow/releases/download/v#{version}/RightMeow-#{version}-macos.zip",
      verified: "github.com/abraham/right-meow/"
  name "Right Meow"
  desc "Focus on the next GitHub task"
  homepage "https://github.com/abraham/right-meow"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "RightMeow.app"

  zap trash: [
    "~/Library/Application Support/RightMeow",
    "~/Library/Caches/RightMeow",
    "~/Library/Preferences/com.abraham.right-meow.plist",
  ]

  caveats <<~EOS
    Right Meow is not yet notarized with Apple.
    On macOS 26/27, approve the first launch in System Settings:
      1. Open Right Meow once and click "Done" on the Gatekeeper alert.
      2. Open System Settings › Privacy & Security › Security and click "Open Anyway".
    Or clear the quarantine attribute manually after installing or upgrading:
      xattr -dr com.apple.quarantine /Applications/RightMeow.app
  EOS
end
