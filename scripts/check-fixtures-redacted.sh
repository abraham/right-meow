#!/usr/bin/env bash
set -euo pipefail

# Fail if any real GitHub token, private key, or unredacted Bearer secret appears in Tests/ or Features/.
TARGETS=()
[[ -d Tests ]] && TARGETS+=(Tests)
[[ -d Features ]] && TARGETS+=(Features)

if [[ ${#TARGETS[@]} -eq 0 ]]; then
  echo "No Tests/ or Features/ directories to scan."
  exit 0
fi

PATTERN='(ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|ghu_[A-Za-z0-9]{20,}|ghs_[A-Za-z0-9]{20,}|ghr_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|Authorization:[[:space:]]*Bearer[[:space:]]+[^[:space:]R\[]+)'

if grep -rnE --exclude-dir=.build "$PATTERN" "${TARGETS[@]}"; then
  echo "ERROR: Potential unredacted secret found in test fixtures or features." >&2
  exit 1
fi

echo "Fixture secret scan passed."
