#!/usr/bin/env bash
set -euo pipefail

VERSION=""
SHA256=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2:-}"
      shift 2
      ;;
    --sha256)
      SHA256="${2:-}"
      shift 2
      ;;
    *)
      if [[ -d "$1" ]]; then
        DIST_DIR="$1"
        SHA_FILE="$(find "$DIST_DIR" -maxdepth 1 -name 'RightMeow-*-macos.zip.sha256' | head -n 1)"
        if [[ -z "$SHA_FILE" ]]; then
          echo "error: no RightMeow-*-macos.zip.sha256 file found in $DIST_DIR" >&2
          exit 2
        fi
        SHA_BASENAME="$(basename "$SHA_FILE")"
        VERSION="${SHA_BASENAME#RightMeow-}"
        VERSION="${VERSION%-macos.zip.sha256}"
        SHA256="$(awk '{print $1}' "$SHA_FILE")"
        shift
      else
        echo "Unknown argument: $1" >&2
        echo "Usage: $0 --version <semver> --sha256 <sha256> | $0 <dist-dir>" >&2
        exit 2
      fi
      ;;
  esac
done

VERSION="${VERSION#v}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "error: invalid version '${VERSION}'" >&2
  exit 2
fi

if [[ ! "$SHA256" =~ ^[0-9a-fA-F]{64}$ ]]; then
  echo "error: invalid sha256 '${SHA256}' (expected 64 hex characters)" >&2
  exit 2
fi

SHA256_LOWER="$(printf '%s' "$SHA256" | tr '[:upper:]' '[:lower:]')"

cat <<RUBY
cask "right-meow" do
  version "${VERSION}"
  sha256 "${SHA256_LOWER}"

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
RUBY
