#!/usr/bin/env bash
set -euo pipefail

MACOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$MACOS_ROOT"

# 1. Fail if any real GitHub token, private key, or unredacted Bearer secret appears in Tests/ or Features/.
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

# 2. Validate Gherkin syntax across all Features/*.feature files (runs on macOS and ubuntu-latest).
if [[ -d Features ]]; then
  python3 - <<'PY'
import glob
import re
import sys

feature_files = sorted(glob.glob("Features/*.feature"))
if not feature_files:
    print("ERROR: No .feature files found in Features/", file=sys.stderr)
    sys.exit(1)

STEP_RE = re.compile(r"^(Given|When|Then|And|But)\s+(.+)$")
TAG_RE = re.compile(r"^(@[A-Za-z0-9_.-]+)(\s+@[A-Za-z0-9_.-]+)*$")
errors = []

for path in feature_files:
    with open(path, "r", encoding="utf-8") as fh:
        lines = fh.readlines()

    feature_count = 0
    scenario_count = 0
    in_feature_header = False
    in_block = None  # "background" | "scenario" | "examples"
    seen_primary_step = False
    in_docstring = False
    pending_tags = False
    table_cols = None

    for lineno, raw in enumerate(lines, start=1):
        stripped = raw.strip()

        if in_docstring:
            if stripped.startswith('"""'):
                in_docstring = False
            continue

        if stripped.startswith('"""'):
            if in_block not in ("background", "scenario") or not seen_primary_step:
                errors.append(f"{path}:{lineno}: Docstring must immediately follow a step")
            in_docstring = True
            table_cols = None
            continue

        if not stripped or stripped.startswith("#"):
            table_cols = None
            continue

        if stripped.startswith("@"):
            if not TAG_RE.match(stripped):
                errors.append(f"{path}:{lineno}: Malformed Gherkin tag line: {stripped}")
            pending_tags = True
            table_cols = None
            continue

        if stripped.startswith("Feature:"):
            title = stripped[len("Feature:"):].strip()
            if not title:
                errors.append(f"{path}:{lineno}: Feature header requires a title")
            feature_count += 1
            if feature_count > 1:
                errors.append(f"{path}:{lineno}: Multiple Feature headers in one file")
            in_feature_header = True
            in_block = None
            seen_primary_step = False
            pending_tags = False
            table_cols = None
            continue

        if stripped.startswith("Background:"):
            if feature_count == 0:
                errors.append(f"{path}:{lineno}: Background declared before Feature")
            if pending_tags:
                errors.append(f"{path}:{lineno}: Tags cannot be placed directly on Background")
            in_feature_header = False
            in_block = "background"
            seen_primary_step = False
            pending_tags = False
            table_cols = None
            continue

        if stripped.startswith("Scenario:") or stripped.startswith("Scenario Outline:"):
            if feature_count == 0:
                errors.append(f"{path}:{lineno}: Scenario declared before Feature")
            prefix = "Scenario Outline:" if stripped.startswith("Scenario Outline:") else "Scenario:"
            if not stripped[len(prefix):].strip():
                errors.append(f"{path}:{lineno}: {prefix} requires a title")
            scenario_count += 1
            in_feature_header = False
            in_block = "scenario"
            seen_primary_step = False
            pending_tags = False
            table_cols = None
            continue

        if stripped.startswith("Examples:"):
            if in_block != "scenario":
                errors.append(f"{path}:{lineno}: Examples must follow a Scenario Outline")
            in_feature_header = False
            in_block = "examples"
            pending_tags = False
            table_cols = None
            continue

        if stripped.startswith("|"):
            if not stripped.endswith("|") or stripped.count("|") < 2:
                errors.append(f"{path}:{lineno}: Malformed Gherkin table row")
            else:
                cols = len(stripped.split("|")) - 2
                if table_cols is None:
                    table_cols = cols
                elif cols != table_cols:
                    errors.append(f"{path}:{lineno}: Inconsistent table column count ({cols} vs {table_cols})")
            continue

        table_cols = None

        if pending_tags:
            errors.append(f"{path}:{lineno}: Dangling @tag before '{stripped}'")
            pending_tags = False

        step_match = STEP_RE.match(stripped)
        if step_match:
            keyword = step_match.group(1)
            if in_block not in ("background", "scenario"):
                errors.append(f"{path}:{lineno}: Step '{keyword}' outside Background or Scenario")
            elif keyword in ("And", "But") and not seen_primary_step:
                errors.append(f"{path}:{lineno}: '{keyword}' step cannot start a block before Given/When/Then")
            else:
                if keyword in ("Given", "When", "Then"):
                    seen_primary_step = True
            in_feature_header = False
            continue

        if in_feature_header:
            # Narrative description lines under Feature: are valid Gherkin.
            continue

        errors.append(f"{path}:{lineno}: Unrecognized Gherkin syntax: {stripped}")

    if in_docstring:
        errors.append(f"{path}: Unterminated docstring")
    if pending_tags:
        errors.append(f"{path}: Trailing @tag at end of file")
    if feature_count == 0:
        errors.append(f"{path}: Missing Feature header")
    if scenario_count == 0:
        errors.append(f"{path}: Must define at least one Scenario")

if errors:
    for err in errors:
        print(f"GHERKIN ERROR: {err}", file=sys.stderr)
    sys.exit(1)

print(f"Gherkin syntax validation passed ({len(feature_files)} feature files).")
PY
fi

