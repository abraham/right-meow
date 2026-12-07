#!/usr/bin/env bash
# Lints Swift formatting and style rules with the toolchain's swift-format (config: .swift-format).
#   ./scripts/swift-lint.sh         Fail on any violation (CI, `make format-check`).
#   ./scripts/swift-lint.sh --fix   Rewrite files in place (`make format`).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SOURCES=(Sources Tests Package.swift)

if [[ "${1:-}" == "--fix" ]]; then
  swift format format --in-place --parallel --recursive "${SOURCES[@]}"
  echo "Formatted ${SOURCES[*]}"
else
  swift format lint --strict --parallel --recursive "${SOURCES[@]}"
  echo "swift-format: no violations in ${SOURCES[*]}"
fi
