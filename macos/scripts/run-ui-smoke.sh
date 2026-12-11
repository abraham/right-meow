#!/usr/bin/env bash
set -euo pipefail

MACOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$MACOS_ROOT"

BUILD_DIR="$MACOS_ROOT/build"
APP_BUNDLE="$BUILD_DIR/RightMeow.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_ICON_SRC="$MACOS_ROOT/Sources/RightMeowApp/Resources/AppIcon.icns"
REPORT_FILE="$BUILD_DIR/ui-smoke-report.json"

if [[ ! -f "$APP_ICON_SRC" ]]; then
  echo "error: expected app icon at $APP_ICON_SRC" >&2
  exit 1
fi

mkdir -p "$APP_MACOS" "$APP_RESOURCES"

echo "==> Building RightMeow executable with the UITesting trait..."
swift build --product RightMeow --traits UITesting
BIN_PATH="$(swift build --traits UITesting --show-bin-path)/RightMeow"

if [[ ! -x "$BIN_PATH" ]]; then
  echo "error: expected built binary at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling build/RightMeow.app bundle..."
cp "$BIN_PATH" "$APP_MACOS/RightMeow"
chmod +x "$APP_MACOS/RightMeow"
cp "$APP_ICON_SRC" "$APP_RESOURCES/AppIcon.icns"

cat > "$APP_CONTENTS/Info.plist" <<'PLIST'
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
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

SCENARIOS=(
  "onboarding"
  "authenticated-focus"
  "workspace-switch"
  "activity-log"
  "review-error-draft"
  "snooze-to-empty"
  "copilot-available"
  "copilot-unavailable"
  "rapid-triage"
  "storage-unavailable"
)

RESULTS_TMP="$(mktemp)"
trap 'rm -f "$RESULTS_TMP"' EXIT

FAILED=0
echo "==> Running macOS UI smoke suite against $APP_BUNDLE..."
for scenario in "${SCENARIOS[@]}"; do
  EXTRA_FLAG=""
  if [[ "$scenario" == "rapid-triage" ]]; then
    EXTRA_FLAG="--reduce-motion"
  fi

  if [[ -n "$EXTRA_FLAG" ]]; then
    OUTPUT="$("$APP_MACOS/RightMeow" --uitesting "--scenario=$scenario" --smoke-verify "$EXTRA_FLAG" 2>&1)" || STATUS=$?
  else
    OUTPUT="$("$APP_MACOS/RightMeow" --uitesting "--scenario=$scenario" --smoke-verify 2>&1)" || STATUS=$?
  fi
  STATUS="${STATUS:-0}"

  JSON_LINE="$(printf '%s\n' "$OUTPUT" | tail -n 1)"
  if [[ "$STATUS" -ne 0 ]]; then
    echo "  [FAIL] $scenario (exit $STATUS): $OUTPUT" >&2
    FAILED=1
  else
    echo "  [PASS] $scenario: $JSON_LINE"
  fi

  if [[ "$JSON_LINE" == \{*\} ]]; then
    printf '%s\n' "$JSON_LINE" >> "$RESULTS_TMP"
  else
    printf '{"scenario":"%s","passed":false,"durationMs":0,"checks":[],"error":"Non-JSON smoke output"}\n' "$scenario" >> "$RESULTS_TMP"
    FAILED=1
  fi
  unset STATUS
done

# Emit structured JSON array report for CI artifact upload
{
  printf '{\n  "suite": "RightMeow macOS UI Smoke",\n  "bundle": "build/RightMeow.app",\n  "results": [\n'
  FIRST=1
  while IFS= read -r line; do
    if [[ "$FIRST" -eq 0 ]]; then
      printf ',\n'
    fi
    FIRST=0
    printf '    %s' "$line"
  done < "$RESULTS_TMP"
  printf '\n  ]\n}\n'
} > "$REPORT_FILE"

echo "==> Wrote UI smoke report to $REPORT_FILE"

if [[ "$FAILED" -ne 0 ]]; then
  echo "UI smoke suite failed." >&2
  exit 1
fi

echo "All ${#SCENARIOS[@]} macOS UI smoke scenarios passed."
