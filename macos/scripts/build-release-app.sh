#!/usr/bin/env bash
set -euo pipefail

MACOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$MACOS_ROOT"

VERSION=""
BUILD_NUMBER=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2:-}"
      shift 2
      ;;
    --build-number)
      BUILD_NUMBER="${2:-}"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Usage: $0 --version <semver> [--build-number <int>]" >&2
      exit 2
      ;;
  esac
done

VERSION="${VERSION#v}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "error: --version must be a valid semantic version (got '${VERSION}')" >&2
  exit 2
fi

if [[ -z "$BUILD_NUMBER" ]]; then
  BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
fi
if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "error: --build-number must be an integer (got '${BUILD_NUMBER}')" >&2
  exit 2
fi

BUILD_DIR="$MACOS_ROOT/build"
APP_BUNDLE="$BUILD_DIR/RightMeow.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_ICON_SRC="$MACOS_ROOT/Sources/RightMeowApp/Resources/AppIcon.icns"
ZIP_NAME="RightMeow-${VERSION}-macos.zip"
ZIP_PATH="$BUILD_DIR/$ZIP_NAME"
SHA_PATH="$ZIP_PATH.sha256"
GITHUB_CLIENT_ID="${RIGHT_MEOW_GITHUB_CLIENT_ID:-Ov23ctLPYoMlc3t2I4pm}"

if [[ ! -f "$APP_ICON_SRC" ]]; then
  echo "error: expected app icon at $APP_ICON_SRC" >&2
  exit 1
fi

echo "==> Building RightMeow release binary (arm64, version ${VERSION}, build ${BUILD_NUMBER})..."
swift build -c release --arch arm64 --product RightMeow
BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/RightMeow"

if [[ ! -x "$BIN_PATH" ]]; then
  echo "error: expected release binary at $BIN_PATH" >&2
  exit 1
fi

# The UITesting trait (offline fixtures + test doubles) must never ship.
if strings "$BIN_PATH" | grep -q -- '--uitesting'; then
  echo "error: release binary contains --uitesting code; build without the UITesting trait" >&2
  exit 1
fi

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE" "$ZIP_PATH" "$SHA_PATH"
mkdir -p "$APP_MACOS" "$APP_RESOURCES"
cp "$BIN_PATH" "$APP_MACOS/RightMeow"
chmod +x "$APP_MACOS/RightMeow"
cp "$APP_ICON_SRC" "$APP_RESOURCES/AppIcon.icns"

cat > "$APP_CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>RightMeow</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.abraham.right-meow</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Right Meow</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>RightMeowGitHubClientID</key>
  <string>${GITHUB_CLIENT_ID}</string>
</dict>
</plist>
PLIST

echo "==> Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Creating archive $ZIP_PATH with ditto..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Computing SHA-256 checksum..."
(
  cd "$BUILD_DIR"
  shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256"
  shasum -a 256 -c "$ZIP_NAME.sha256"
)

echo "Release archive ready: $ZIP_PATH"
