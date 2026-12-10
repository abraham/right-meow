#!/usr/bin/env bash
# Live, read-only check of the fetch redesign's budgets (docs/github-fetch-redesign.md §2).
#
# Runs the app's real sync path (WorkspaceCoordinator + GitHubSyncClient over URLSession, in-memory caches) against a
# workspace using the GitHub CLI's token: a cold start, then steady-state background syncs. Reports time to first
# card, steady-state wall time and GraphQL request count, the largest request, 502/504 timeouts, and focused-card
# requests. Only reads (GraphQL queries, GET /notifications, GET /agents/tasks, avatars); never mutates anything.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: bench-sync.sh --scope <org:NAME|user:LOGIN> [options]

Options:
  --scope QUALIFIER   org:NAME for an organization workspace, or user:LOGIN for Personal (required)
  --runs N            Steady-state syncs after the cold start (default: 3)
  --pause SECONDS     Wait between steady-state syncs (default: 5; keep under ~45 so TTLs stay fresh)
  --verbose           Also list every GraphQL request with its start offset, duration, status, and nodes/cost
  -h, --help          Show this help

Requires: gh (authenticated).
USAGE
}

SCOPE=""
RUNS=3
PAUSE=5
while [[ $# -gt 0 ]]; do
  case "$1" in
    --scope) SCOPE="$2"; shift 2 ;;
    --runs) RUNS="$2"; shift 2 ;;
    --pause) PAUSE="$2"; shift 2 ;;
    --verbose) export RIGHT_MEOW_BENCH_VERBOSE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 2 ;;
  esac
done
if [[ -z "$SCOPE" ]]; then
  usage
  exit 2
fi

MACOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$MACOS_ROOT"

RIGHT_MEOW_BENCH_TOKEN="$(gh auth token)"
RIGHT_MEOW_BENCH_LOGIN="$(gh api user --jq .login)"
RIGHT_MEOW_BENCH_OAUTH_SCOPES="$(gh api -i user 2>/dev/null | awk -F': ' 'tolower($1) == "x-oauth-scopes" { print $2 }' | tr -d '\r')"
export RIGHT_MEOW_BENCH_TOKEN RIGHT_MEOW_BENCH_LOGIN RIGHT_MEOW_BENCH_OAUTH_SCOPES
export RIGHT_MEOW_BENCH_SCOPE="$SCOPE" RIGHT_MEOW_BENCH_RUNS="$RUNS" RIGHT_MEOW_BENCH_PAUSE="$PAUSE"

echo "==> Benchmarking $SCOPE as $RIGHT_MEOW_BENCH_LOGIN (1 cold start + $RUNS steady-state syncs)..."
OUTPUT="$(./scripts/run-tests.sh --filter LiveSyncBenchmarkTests 2>&1)" || STATUS=$?
printf '%s\n' "$OUTPUT" | sed -n -e 's/^BENCH-SLOWEST /slowest: /p' -e 's/^BENCH-TRACE /  /p' -e 's/^BENCH //p'
if ! printf '%s\n' "$OUTPUT" | grep -q "^BENCH"; then
  echo "error: the benchmark produced no results:" >&2
  printf '%s\n' "$OUTPUT" | grep -E "error:|Test run" >&2 || printf '%s\n' "$OUTPUT" | tail -20 >&2
  exit 1
fi
if printf '%s\n' "$OUTPUT" | grep -q "recorded an issue"; then
  printf '%s\n' "$OUTPUT" | grep "recorded an issue" >&2
fi
exit "${STATUS:-0}"
