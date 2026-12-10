#!/usr/bin/env bash
# Read-only GraphQL cost benchmark for the fetch redesign (docs/github-fetch-redesign.md, Phase 0).
#
# Times the planned discovery (T0) searches and each hydration profile (T1–T3 via `nodes(ids:)`) against a
# real workspace using the GitHub CLI's token, alongside the pre-redesign work-search selection for comparison.
# Only issues GraphQL queries; never mutates anything.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: bench-graphql.sh --scope <org:NAME|user:LOGIN> [options]

Options:
  --scope QUALIFIER       Search qualifier for the workspace, e.g. org:acme or user:octocat (required)
  --runs N                Repeat each measurement N times (default: 1). The first run is reported as
                          "cold"; the median of later runs as "warm" (GitHub caches computed fields)
  --pause SECONDS         Pause between requests to stay clear of secondary rate limits (default: 3)
  --sizes "5 10 25"       Node counts for nodes(ids:) hydration profiles
  --discovery-sizes "25 50 100"
                          Page sizes for T0 discovery searches
  --profiles REGEX        Only measure profiles whose label matches REGEX (discovery always runs to collect IDs)
  --timeout SECONDS       Abort a single request after SECONDS and record it as "timeout" (default: 30)
  --out FILE              Also write the Markdown results table to FILE
  -h, --help              Show this help

Requires: gh (authenticated), jq, perl.
USAGE
}

SCOPE=""
RUNS=1
PAUSE=3
SIZES="5 10 25"
DISCOVERY_SIZES="25 50 100"
OUT=""
PROFILES=".*"
TIMEOUT=30

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scope) SCOPE="$2"; shift 2 ;;
    --runs) RUNS="$2"; shift 2 ;;
    --pause) PAUSE="$2"; shift 2 ;;
    --sizes) SIZES="$2"; shift 2 ;;
    --discovery-sizes) DISCOVERY_SIZES="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --profiles) PROFILES="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ ! "$SCOPE" =~ ^(org|user):[A-Za-z0-9._-]+$ ]]; then
  echo "error: --scope must look like org:NAME or user:LOGIN" >&2
  usage >&2
  exit 2
fi
for tool in gh jq perl; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool is required" >&2; exit 1; }
done
gh auth status >/dev/null 2>&1 || { echo "error: run 'gh auth login' first" >&2; exit 1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
ERR_FILE="$WORK_DIR/stderr"
RESULTS="$WORK_DIR/results.tsv"
: >"$RESULTS"

# --- Selections (keep in sync with docs/github-fetch-redesign.md §4) -------------------------------------------

T0_SELECTION='
  __typename
  ... on PullRequest { id number state isDraft updatedAt repository { name isArchived owner { login } } }
  ... on Issue { id number state updatedAt repository { name isArchived owner { login } } }'

PROJECT_STATUS='projectItems(first: 10, includeArchived: false) {
  nodes { status: fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } } } }'

PR_T1_CORE='title url author { login __typename } labels(first: 20) { nodes { name } } reviewDecision additions deletions
  comments(last: 1) { nodes { author { login __typename } updatedAt } }
  reviews(last: 1) { nodes { author { login __typename } submittedAt } }
  commits(last: 1) { nodes { commit { committedDate author { user { login } } } } }'

# t1-core split into parts, to find which fields make it expensive.
PR_T1_TEXT='title url author { login __typename } labels(first: 20) { nodes { name } }'
PR_T1_REVIEW_DECISION='reviewDecision'
PR_T1_DIFFSTAT='additions deletions'
PR_T1_ACTIVITY='comments(last: 1) { nodes { author { login __typename } updatedAt } }
  reviews(last: 1) { nodes { author { login __typename } submittedAt } }
  commits(last: 1) { nodes { commit { committedDate author { user { login } } } } }'

PR_T1_REVIEW_REQUESTS='reviewRequests(first: 20) {
  nodes { requestedReviewer { __typename ... on User { login } ... on Team { slug } } } }'

PR_T2_OWNER='mergeable reviewThreads(first: 20) { nodes { isResolved } }
  commits(last: 1) { nodes { commit {
    statusCheckRollup { state contexts(first: 1) {
      checkRunCountsByState { state count } statusContextCountsByState { state count } } }
    checkSuites(first: 20) { nodes { conclusion workflowRun { databaseId } } } } } }'

PR_T2_REVIEWER='commits(last: 1) { nodes { commit {
  statusCheckRollup { state }
  checkSuites(first: 20) { nodes { conclusion workflowRun { databaseId } } } } } }'

PR_T2_MERGE_STATE='mergeStateStatus'

PR_T3_META="repository { viewerPermission } $PROJECT_STATUS"

# Pre-redesign work-search PR selection (every field for every PR), kept as the comparison baseline.
PR_LEGACY="id number title url state isDraft updatedAt additions deletions
  repository { name isArchived owner { login } viewerPermission }
  author { login __typename avatarUrl(size: 64) }
  mergeable reviewDecision
  $PR_T1_REVIEW_REQUESTS
  commits(last: 1) { nodes { commit { committedDate author { user { login } }
    statusCheckRollup { state contexts(first: 50) { nodes { __typename
      ... on CheckRun { conclusion status } ... on StatusContext { state } } } }
    checkSuites(first: 20) { nodes { conclusion workflowRun { databaseId } } } } } }
  reviews(last: 1) { nodes { author { login __typename } submittedAt updatedAt } }
  reviewThreads(first: 20) { nodes { isResolved } }
  labels(first: 20) { nodes { name } }
  $PROJECT_STATUS
  comments(last: 1) { nodes { author { login __typename } updatedAt } }"

ISSUE_T1_CORE='title url author { login __typename } labels(first: 20) { nodes { name } }
  issueType { name } issueDependenciesSummary { blockedBy } parent { id }
  comments(last: 1) { nodes { author { login __typename } updatedAt } }'

ISSUE_T3_META="$PROJECT_STATUS"

parent_chain() {
  local depth="$1"
  if [[ "$depth" -le 0 ]]; then return; fi
  printf 'parent { number repository { name owner { login } } %s }' "$(parent_chain $((depth - 1)))"
}

# Pre-redesign work-search Issue selection (7-level parent chain inline), kept as the comparison baseline.
ISSUE_LEGACY="id number title url state updatedAt
  repository { name isArchived owner { login } }
  author { login __typename avatarUrl(size: 64) }
  issueType { name } issueDependenciesSummary { blockedBy }
  labels(first: 20) { nodes { name } }
  $PROJECT_STATUS
  $(parent_chain 7)
  comments(last: 1) { nodes { author { login __typename } updatedAt } }"

# --- Helpers -----------------------------------------------------------------------------------------------------

now_ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }

LAST_MS=0
LAST_STATUS=""
LAST_BODY=""

# Sends one GraphQL request; sets LAST_MS, LAST_STATUS, and LAST_BODY.
run_graphql() {
  local query="$1" variables="$2" payload start end rc
  payload="$(jq -n --arg q "$query" --argjson v "$variables" '{query: $q, variables: $v}')"
  start="$(now_ms)"
  set +e
  # gh has no request timeout; perl's alarm kills a hung request (exit 142).
  LAST_BODY="$(perl -e 'alarm shift; exec @ARGV' "$TIMEOUT" gh api graphql --input - <<<"$payload" 2>"$ERR_FILE")"
  rc=$?
  set -e
  end="$(now_ms)"
  LAST_MS=$((end - start))
  if [[ $rc -eq 142 ]]; then
    LAST_STATUS="timeout"
  elif [[ $rc -eq 0 ]]; then
    LAST_STATUS="200"
  elif grep -qi "secondary rate limit" "$ERR_FILE"; then
    echo "error: hit GitHub's secondary rate limit; wait a few minutes and rerun with a larger --pause" >&2
    exit 1
  else
    LAST_STATUS="$(grep -oE 'HTTP [0-9]{3}' "$ERR_FILE" | head -1 | cut -d' ' -f2 || true)"
    if [[ -z "$LAST_STATUS" ]] && jq -e '.errors' <<<"$LAST_BODY" >/dev/null 2>&1; then
      LAST_STATUS="200+errors"
    fi
    LAST_STATUS="${LAST_STATUS:-error}"
  fi
}

returned_nodes() {
  jq '[.data // {} | to_entries[] | select(.key != "rateLimit") | .value
       | if type == "array" then .[] elif type == "object" and has("nodes") then .nodes[] else empty end
       | select(. != null)] | length' <<<"$1" 2>/dev/null || echo 0
}

query_cost() { jq -r '.data.rateLimit.cost // "-"' <<<"$1" 2>/dev/null || echo "-"; }

# measure LABEL REQUESTED QUERY VARIABLES — repeats RUNS times and records one results row.
measure() {
  local label="$1" requested="$2" query="$3" variables="$4" run times=() statuses=()
  if [[ ! "$label" =~ $PROFILES ]] && [[ "$label" != discovery/* ]]; then
    return
  fi
  for ((run = 1; run <= RUNS; run++)); do
    run_graphql "$query" "$variables"
    times+=("$LAST_MS")
    statuses+=("$LAST_STATUS")
    printf '  %-34s %4s nodes  %6d ms  %s\n' "$label" "$requested" "$LAST_MS" "$LAST_STATUS" >&2
    sleep "$PAUSE"
  done
  local cold warm="-" warm_sorted max returned cost status
  cold="${times[0]}"
  if [[ ${#times[@]} -gt 1 ]]; then
    warm_sorted="$(printf '%s\n' "${times[@]:1}" | sort -n)"
    warm="$(sed -n "$((${#times[@]} / 2))p" <<<"$warm_sorted")"
  fi
  max="$(printf '%s\n' "${times[@]}" | sort -n | tail -1)"
  returned="$(returned_nodes "$LAST_BODY")"
  cost="$(query_cost "$LAST_BODY")"
  status="$(printf '%s\n' "${statuses[@]}" | sort -u | paste -sd, -)"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$label" "$requested" "$returned" "$cold" "$warm" "$max" "$cost" "$status" >>"$RESULTS"
}

search_query() {
  local alias="$1" first="$2" selection="$3"
  printf 'query($q: String!) { rateLimit { cost } %s: search(query: $q, type: ISSUE, first: %s) {
    pageInfo { hasNextPage } nodes { %s } } }' "$alias" "$first" "$selection"
}

nodes_query() {
  local type="$1" selection="$2"
  printf 'query($ids: [ID!]!) { rateLimit { cost } nodes(ids: $ids) { __typename ... on %s { %s } } }' \
    "$type" "$selection"
}

# --- Benchmarks --------------------------------------------------------------------------------------------------

SEARCHES=(
  "authoredPRs|is:pr is:open archived:false author:@me $SCOPE sort:updated-desc"
  "assignedPRs|is:pr is:open archived:false assignee:@me $SCOPE sort:updated-desc"
  "reviewRequestedPRs|is:pr is:open archived:false review-requested:@me $SCOPE sort:updated-desc"
  "assignedIssues|is:issue is:open archived:false assignee:@me $SCOPE sort:updated-desc"
  "mentionedItems|is:open archived:false mentions:@me $SCOPE sort:updated-desc"
)
if [[ "$SCOPE" == user:* ]]; then
  SEARCHES+=("namespaceItems|is:open archived:false $SCOPE sort:updated-desc")
fi

PR_IDS="$WORK_DIR/pr_ids"
ISSUE_IDS="$WORK_DIR/issue_ids"
: >"$PR_IDS"
: >"$ISSUE_IDS"
LARGEST_DISCOVERY="$(tr ' ' '\n' <<<"$DISCOVERY_SIZES" | sort -n | tail -1)"

echo "==> T0 discovery searches ($SCOPE)" >&2
for entry in "${SEARCHES[@]}"; do
  alias="${entry%%|*}"
  search="${entry#*|}"
  vars="$(jq -n --arg q "$search" '{q: $q}')"
  for size in $DISCOVERY_SIZES; do
    measure "discovery/$alias" "$size" "$(search_query "$alias" "$size" "$T0_SELECTION")" "$vars"
    if [[ "$size" == "$LARGEST_DISCOVERY" ]]; then
      jq -r '.data[]? | .nodes? // [] | .[] | select(.__typename == "PullRequest") | .id' <<<"$LAST_BODY" >>"$PR_IDS"
      jq -r '.data[]? | .nodes? // [] | .[] | select(.__typename == "Issue") | .id' <<<"$LAST_BODY" >>"$ISSUE_IDS"
    fi
  done
done

echo "==> Pre-redesign work-search selection (page size 10)" >&2
for entry in "${SEARCHES[@]}"; do
  alias="${entry%%|*}"
  search="${entry#*|}"
  vars="$(jq -n --arg q "$search" '{q: $q}')"
  measure "legacy/search/$alias" 10 \
    "$(search_query "$alias" 10 "__typename ... on PullRequest { $PR_LEGACY } ... on Issue { $ISSUE_LEGACY }")" "$vars"
done

# Each measurement takes the next window of discovered IDs (wrapping), so requests mostly hit nodes that no earlier
# profile just warmed in GitHub's caches.
hydrate_profiles() {
  local type="$1" ids_file="$2" cursor=0
  shift 2
  local unique total
  unique="$(sort -u "$ids_file" | jq -R . | jq -sc .)"
  total="$(jq length <<<"$unique")"
  echo "==> $type hydration profiles ($total unique nodes discovered)" >&2
  if [[ "$total" -eq 0 ]]; then
    return
  fi
  local spec label selection size ids
  for spec in "$@"; do
    label="${spec%%|*}"
    selection="${spec#*|}"
    for size in $SIZES; do
      if [[ "$size" -gt "$total" ]]; then
        continue
      fi
      ids="$(jq -c --argjson start "$cursor" --argjson n "$size" \
        '(. + .) as $wrapped | {ids: $wrapped[$start:($start + $n)]}' <<<"$unique")"
      cursor=$(((cursor + size) % total))
      measure "$label" "$size" "$(nodes_query "$type" "$selection")" "$ids"
    done
  done
}

hydrate_profiles PullRequest "$PR_IDS" \
  "pr/t1-core|$PR_T1_CORE" \
  "pr/t1-text|$PR_T1_TEXT" \
  "pr/t1-review-decision|$PR_T1_REVIEW_DECISION" \
  "pr/t1-diffstat|$PR_T1_DIFFSTAT" \
  "pr/t1-activity|$PR_T1_ACTIVITY" \
  "pr/t1-review-requests|$PR_T1_REVIEW_REQUESTS" \
  "pr/t2-owner-health|$PR_T2_OWNER" \
  "pr/t2-reviewer-health|$PR_T2_REVIEWER" \
  "pr/t2-merge-state|$PR_T2_MERGE_STATE" \
  "pr/t3-meta|$PR_T3_META" \
  "pr/legacy-full|$PR_LEGACY"

hydrate_profiles Issue "$ISSUE_IDS" \
  "issue/t1-core|$ISSUE_T1_CORE" \
  "issue/t3-meta|$ISSUE_T3_META" \
  "issue/legacy-full|$ISSUE_LEGACY"

# --- Report ------------------------------------------------------------------------------------------------------

report() {
  echo "| Profile | Requested | Returned | Cold ms | Warm ms | Max ms | Cold ms/node | Cost | Status |"
  echo "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |"
  while IFS=$'\t' read -r label requested returned cold warm max cost status; do
    local per_node="-"
    if [[ "$returned" -gt 0 ]]; then
      per_node=$((cold / returned))
    fi
    echo "| \`$label\` | $requested | $returned | $cold | $warm | $max | $per_node | $cost | $status |"
  done <"$RESULTS"
}

echo >&2
report
if [[ -n "$OUT" ]]; then
  report >"$OUT"
  echo "Wrote $OUT" >&2
fi
