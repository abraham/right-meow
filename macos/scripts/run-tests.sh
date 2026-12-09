#!/usr/bin/env bash
set -euo pipefail

MACOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$MACOS_ROOT"

DEVELOPER_DIR_PATH="$(xcode-select -p 2>/dev/null || true)"
CLT_PLUGINS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"

if [[ "$DEVELOPER_DIR_PATH" == "/Library/Developer/CommandLineTools" && -f "$CLT_PLUGINS/libTestingMacros.dylib" ]]; then
  exec swift test -Xswiftc -plugin-path -Xswiftc "$CLT_PLUGINS" "$@"
else
  exec swift test "$@"
fi
