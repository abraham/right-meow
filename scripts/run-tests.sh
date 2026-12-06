#!/usr/bin/env bash
set -euo pipefail

DEVELOPER_DIR_PATH="$(xcode-select -p 2>/dev/null || true)"
CLT_PLUGINS="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"

if [[ "$DEVELOPER_DIR_PATH" == "/Library/Developer/CommandLineTools" && -f "$CLT_PLUGINS/libTestingMacros.dylib" ]]; then
  exec swift test -Xswiftc -plugin-path -Xswiftc "$CLT_PLUGINS" "$@"
else
  exec swift test "$@"
fi
