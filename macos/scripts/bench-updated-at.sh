#!/usr/bin/env bash
# updatedAt bump matrix for the fetch redesign (docs/github-fetch-redesign.md, Phase 0).
#
# Determines which changes advance an issue's or PR's `updatedAt`, which decides whether a field can be
# refetched only when `updatedAt` moves (tier T1) or needs a TTL (tier T2/T3). This WRITES to the given
# sandbox repository: it creates two issues, a branch, a pull request, a label, comments, a commit status, and
# a commit on the default branch, then closes/deletes what it can. Use a throwaway repository you own.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: bench-updated-at.sh --repo OWNER/REPO --yes [--settle SECONDS]

  --repo OWNER/REPO   Sandbox repository you own (it will be written to)
  --yes               Confirm that the repository may be modified
  --settle SECONDS    Wait after each change before re-reading updatedAt (default: 15; bumps can lag > 4 s)

Requires: gh (authenticated with the `repo` scope), jq.
USAGE
}

REPO=""
CONFIRMED=0
SETTLE=15
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --yes) CONFIRMED=1; shift ;;
    --settle) SETTLE="$2"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ ! "$REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  echo "error: --repo must look like OWNER/REPO" >&2
  usage >&2
  exit 2
fi
if [[ "$CONFIRMED" -ne 1 ]]; then
  echo "error: this script modifies $REPO; rerun with --yes to confirm" >&2
  exit 2
fi
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool is required" >&2; exit 1; }
done

VIEWER="$(gh api user --jq .login)"
PERMISSION="$(gh api "repos/$REPO" --jq '.permissions.admin')"
if [[ "$PERMISSION" != "true" ]]; then
  echo "error: you need admin access to $REPO (it should be a sandbox you own)" >&2
  exit 1
fi

STAMP="rm-bench-$(date +%s)"
LABEL="$STAMP"
BRANCH="$STAMP"
FILE="$STAMP.md"
BASE_FILE="$STAMP-base.md"
DEFAULT_BRANCH="$(gh api "repos/$REPO" --jq .default_branch)"
ROWS=()

ISSUE_A="" ISSUE_B="" PR="" BASE_FILE_SHA=""

cleanup() {
  set +e
  echo "==> Cleaning up" >&2
  [[ -n "$PR" ]] && gh api -X PATCH "repos/$REPO/pulls/$PR" -f state=closed >/dev/null 2>&1
  gh api -X DELETE "repos/$REPO/git/refs/heads/$BRANCH" >/dev/null 2>&1
  [[ -n "$ISSUE_A" ]] && gh api -X PATCH "repos/$REPO/issues/$ISSUE_A" -f state=closed >/dev/null 2>&1
  [[ -n "$ISSUE_B" ]] && gh api -X PATCH "repos/$REPO/issues/$ISSUE_B" -f state=closed >/dev/null 2>&1
  gh api -X DELETE "repos/$REPO/labels/$LABEL" >/dev/null 2>&1
  if [[ -n "$BASE_FILE_SHA" ]]; then
    gh api -X DELETE "repos/$REPO/contents/$BASE_FILE" -f message="Remove $BASE_FILE" \
      -f sha="$BASE_FILE_SHA" -f branch="$DEFAULT_BRANCH" >/dev/null 2>&1
  fi
}
trap cleanup EXIT

updated_at() {
  gh api graphql -f query='query($id: ID!) { node(id: $id) {
    ... on Issue { updatedAt } ... on PullRequest { updatedAt } } }' -f id="$1" --jq '.data.node.updatedAt'
}

# check NODE_LABEL NODE_ID CHANGE_DESCRIPTION COMMAND... — runs COMMAND and records whether updatedAt advanced.
check() {
  local node_label="$1" node_id="$2" change="$3"
  shift 3
  local before after bumped
  before="$(updated_at "$node_id")"
  sleep 1
  "$@" >/dev/null
  sleep "$SETTLE"
  after="$(updated_at "$node_id")"
  bumped="no"
  [[ "$after" != "$before" ]] && bumped="yes"
  printf '  %-6s %-52s %s\n' "$node_label" "$change" "$bumped" >&2
  ROWS+=("| $node_label | $change | $bumped |")
}

echo "==> Creating sandbox issues and pull request in $REPO" >&2
ISSUE_A_JSON="$(gh api "repos/$REPO/issues" -f title="$STAMP target issue" -f body="Right Meow benchmark")"
ISSUE_B_JSON="$(gh api "repos/$REPO/issues" -f title="$STAMP related issue" -f body="Right Meow benchmark")"
ISSUE_A="$(jq -r .number <<<"$ISSUE_A_JSON")"
ISSUE_B="$(jq -r .number <<<"$ISSUE_B_JSON")"
ISSUE_A_NODE="$(jq -r .node_id <<<"$ISSUE_A_JSON")"
ISSUE_B_NODE="$(jq -r .node_id <<<"$ISSUE_B_JSON")"
ISSUE_A_DBID="$(jq -r .id <<<"$ISSUE_A_JSON")"
ISSUE_B_DBID="$(jq -r .id <<<"$ISSUE_B_JSON")"

BASE_SHA="$(gh api "repos/$REPO/git/ref/heads/$DEFAULT_BRANCH" --jq .object.sha)"
gh api "repos/$REPO/git/refs" -f ref="refs/heads/$BRANCH" -f sha="$BASE_SHA" >/dev/null
gh api -X PUT "repos/$REPO/contents/$FILE" -f message="Add $FILE" -f branch="$BRANCH" \
  -f content="$(printf 'line 1\nline 2\n' | base64)" >/dev/null
PR_JSON="$(gh api "repos/$REPO/pulls" -f title="$STAMP pull request" -f head="$BRANCH" -f base="$DEFAULT_BRANCH" \
  -f body="Right Meow benchmark")"
PR="$(jq -r .number <<<"$PR_JSON")"
PR_NODE="$(jq -r .node_id <<<"$PR_JSON")"
PR_HEAD_SHA="$(jq -r .head.sha <<<"$PR_JSON")"
sleep "$SETTLE"

echo "==> Measuring updatedAt changes (viewer: $VIEWER)" >&2

check Issue "$ISSUE_A_NODE" "Label added" \
  gh api "repos/$REPO/issues/$ISSUE_A/labels" -f "labels[]=$LABEL"
check Issue "$ISSUE_A_NODE" "Comment added" \
  gh api "repos/$REPO/issues/$ISSUE_A/comments" -f body="Benchmark comment"
check Issue "$ISSUE_A_NODE" "Blocked-by dependency added (this issue is blocked)" \
  gh api "repos/$REPO/issues/$ISSUE_A/dependencies/blocked_by" -F issue_id="$ISSUE_B_DBID"
check Issue "$ISSUE_A_NODE" "Blocking issue closed (seen on the blocked issue)" \
  gh api -X PATCH "repos/$REPO/issues/$ISSUE_B" -f state=closed
gh api -X PATCH "repos/$REPO/issues/$ISSUE_B" -f state=open >/dev/null
check Issue "$ISSUE_A_NODE" "Parent issue set (sub-issue added; seen on the child)" \
  gh api "repos/$REPO/issues/$ISSUE_B/sub_issues" -F sub_issue_id="$ISSUE_A_DBID"
gh api -X DELETE "repos/$REPO/issues/$ISSUE_B/sub_issue" -F sub_issue_id="$ISSUE_A_DBID" >/dev/null
check Issue "$ISSUE_B_NODE" "Sub-issue added (seen on the parent)" \
  gh api "repos/$REPO/issues/$ISSUE_B/sub_issues" -F sub_issue_id="$ISSUE_A_DBID"

check PR "$PR_NODE" "Label added" \
  gh api "repos/$REPO/issues/$PR/labels" -f "labels[]=$LABEL"
check PR "$PR_NODE" "Commit status posted on head (CI result)" \
  gh api "repos/$REPO/statuses/$PR_HEAD_SHA" -f state=failure -f context="$STAMP"
check PR "$PR_NODE" "Review comment added (new review thread)" \
  gh api "repos/$REPO/pulls/$PR/comments" -f body="Benchmark thread" -f commit_id="$PR_HEAD_SHA" \
  -f path="$FILE" -F line=1 -f side=RIGHT
THREAD_ID="$(gh api graphql -f query='query($id: ID!) { node(id: $id) { ... on PullRequest {
  reviewThreads(first: 5) { nodes { id } } } } }' -f id="$PR_NODE" --jq '.data.node.reviewThreads.nodes[0].id')"
check PR "$PR_NODE" "Review thread resolved" \
  gh api graphql -f query='mutation($id: ID!) { resolveReviewThread(input: { threadId: $id }) { thread { id } } }' \
  -f id="$THREAD_ID"
add_base_file() {
  BASE_FILE_SHA="$(gh api -X PUT "repos/$REPO/contents/$BASE_FILE" -f message="Add $BASE_FILE" \
    -f branch="$DEFAULT_BRANCH" -f content="$(printf 'base\n' | base64)" --jq '.content.sha')"
}
check PR "$PR_NODE" "Base branch advanced (new commit on default branch)" add_base_file
check PR "$PR_NODE" "Head commit pushed (new commit on the PR branch)" \
  gh api -X PUT "repos/$REPO/contents/$STAMP-2.md" -f message="Add $STAMP-2.md" -f branch="$BRANCH" \
  -f content="$(printf 'more\n' | base64)"

echo >&2
echo "| Node | Change | \`updatedAt\` advanced |"
echo "| :--- | :--- | :---: |"
printf '%s\n' "${ROWS[@]}"
echo
echo "Not covered (need extra setup): Projects (v2) Status moves (\`project\` scope + a project), issue type changes"
echo "(organization-owned repositories), review requests and approvals (a second account)."
