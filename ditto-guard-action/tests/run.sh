#!/usr/bin/env bash
# Offline regression tests for ditto-guard-action/scripts/guard.sh.
#
# Runs the real guard.sh end-to-end against fixture findings served by a mock
# `curl` on PATH. No network, API key, or `gh` call is needed.
#
# Usage: bash ditto-guard-action/tests/run.sh [path-to-guard.sh]

set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD_SH="${1:-${TESTS_DIR}/../scripts/guard.sh}"
FIXTURE="${TESTS_DIR}/findings.json"
EXPECTED_REPORT="${TESTS_DIR}/expected-output.md"
SUPPRESSED_FIXTURE="${TESTS_DIR}/suppressed-findings.json"

bash -n "$GUARD_SH"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Minimal pull_request event payload (never reaches the network).
cat > "$TMP/event.json" <<'JSON'
{"number": 1, "pull_request": {"number": 1}, "repository": {"name": "demo", "owner": {"login": "acme"}}}
JSON

# Mock curl: POST /api/v1/pr returns a synchronous analysis id; GET returns $DITTO_MOCK_FINDINGS_FILE.
cat > "$TMP/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  if [[ "$arg" == "POST" ]]; then
    printf '%s\n' '{"success":true,"data":{"prAnalysisId":"mock-analysis-1"}}'
    exit 0
  fi
done
jq -n --slurpfile f "$DITTO_MOCK_FINDINGS_FILE" '{success: true, data: {findings: $f[0], changedFunctions: ($f[0] | length)}}'
MOCK
chmod +x "$TMP/curl"

fail() { echo "FAIL: $1" >&2; exit 1; }
assert_contains() { grep -qF -- "$2" "$1" || { echo "--- $1 ---" >&2; cat "$1" >&2; fail "expected to find: $2"; }; }
assert_not_contains() { if grep -qF -- "$2" "$1"; then echo "--- $1 ---" >&2; cat "$1" >&2; fail "did not expect to find: $2"; fi; }

# Run the real guard.sh with a fixture; echoes the path to stdout log and writes summary to $TMP/summary.md.
run_guard() { # $1 findings json  $2 fail-on
  local summary="$TMP/summary.md" log="$TMP/run.log" rc=0
  : > "$summary"
  PATH="$TMP:$PATH" \
  INPUT_API_URL="https://ditto.invalid" \
  INPUT_FAIL_ON="$2" \
  INPUT_COMMENT=false \
  GITHUB_EVENT_PATH="$TMP/event.json" \
  GITHUB_STEP_SUMMARY="$summary" \
  DITTO_MOCK_FINDINGS_FILE="$1" \
    bash "$GUARD_SH" > "$log" 2>&1 || rc=$?
  echo "$rc" > "$TMP/exit-code"
}

expect_exit() { local got; got="$(cat "$TMP/exit-code")"; [[ "$got" == "$1" ]] || fail "expected exit code $1, got $got ($2)"; }

# 1. Direct jq checks required by issue #117: proven_count == 1 and three distinct labels.
proven_count="$(jq '[.[] | select(.proof == "executed" and ((.divergence.rows // []) | any(.diverged)))] | length' "$FIXTURE")"
[[ "$proven_count" == "1" ]] || fail "jq proven_count expected 1, got $proven_count"

labels="$(jq -r '
  .[] | select(.verdict=="duplicate" or .verdict=="near-duplicate") |
  (if .suppressed == true then
    (if (.proof == "executed" and ((.divergence.rows // []) | any(.diverged))) then "⚪ suppressed, 🔴 proven divergence" elif .proof == "executed" then "⚪ suppressed, 🔴 proven duplicate" else "⚪ suppressed" end)
  else
    (if (.proof == "executed" and ((.divergence.rows // []) | any(.diverged))) then "PROVEN divergence" elif .proof == "executed" then "PROVEN duplicate" else "suspected" end)
  end)
' "$FIXTURE")"
distinct_labels="$(printf '%s\n' "$labels" | sort -u | wc -l)"
[[ "$distinct_labels" == "3" ]] || fail "expected 3 distinct labels, got $distinct_labels: $labels"

# 2. End-to-end on main fixture (executed+diverged, executed+agreed, suspected with null divergence).
run_guard "$FIXTURE" none
expect_exit 0 "fail-on=none"
diff -u "$EXPECTED_REPORT" "$TMP/summary.md" || fail "rendered report does not match tests/expected-output.md"

run_guard "$FIXTURE" proven-divergence
expect_exit 1 "fail-on=proven-divergence with 1 real divergence"
assert_contains "$TMP/run.log" "1 proven divergence(s) found."

run_guard "$FIXTURE" duplicate
expect_exit 1 "fail-on=duplicate with unsuppressed duplicates"

# 3. Only executed-and-agreed + suspected: fail-on=proven-divergence must NOT fail the build.
jq '[.[1], .[2]]' "$FIXTURE" > "$TMP/agreed-only.json"
run_guard "$TMP/agreed-only.json" proven-divergence
expect_exit 0 "fail-on=proven-divergence with only executed-and-agreed and suspected findings"
assert_not_contains "$TMP/summary.md" "🔴 **PROVEN divergence** —"
assert_contains "$TMP/summary.md" "🔴 **PROVEN duplicate** (identical output on 6/6 inputs) —"
assert_contains "$TMP/summary.md" "🟡 suspected —"

# 3b. Defensive null guard: even if proof=="executed" arrives with missing/null divergence.rows, nothing crashes.
jq '[ .[1] | .divergence = null ] + [ .[1] | .divergence = {"executed": true} ]' "$FIXTURE" > "$TMP/missing-rows.json"
run_guard "$TMP/missing-rows.json" proven-divergence
expect_exit 0 "fail-on=proven-divergence with null/missing divergence rows"

# 4. Suppression contract (#116 / contracts.ts): suppression mutes duplicate claims, NEVER proven divergences.
run_guard "$SUPPRESSED_FIXTURE" proven-divergence
expect_exit 1 "fail-on=proven-divergence with a suppressed real divergence"
assert_contains "$TMP/run.log" "1 proven divergence(s) found."
assert_contains "$TMP/summary.md" "⚪ suppressed, 🔴 proven divergence: \`normalizeSkuSuppressed\`"
assert_contains "$TMP/summary.md" "⚪ suppressed, 🔴 proven duplicate: \`capitalizeSuppressed\`"
assert_contains "$TMP/summary.md" "⚪ suppressed: \`notifyUserSuppressed\`"
assert_not_contains "$TMP/summary.md" "proven divergence: \`capitalizeSuppressed\`"

run_guard "$SUPPRESSED_FIXTURE" duplicate
expect_exit 0 "fail-on=duplicate with all findings suppressed"

# 5. Sticky PR comment surface (COMMENT=true) posts/patches the exact rendered report via mock gh.
cat > "$TMP/gh" <<'MOCK_GH'
#!/usr/bin/env bash
set -euo pipefail
echo "GH_CALL: $*" >> "$GH_LOG"
if [[ "$1" == "api" && "$2" == repos/*issues/*/comments ]]; then
  if [[ "${GH_EXISTING:-0}" == "1" ]]; then
    printf '%s\n' '[{"id":555,"body":"<!-- ditto-guard -->\nold"}]'
  else
    printf '%s\n' '[]'
  fi
  exit 0
fi
if [[ "$1" == "pr" && "$2" == "comment" ]]; then
  prev=""
  for a in "$@"; do
    [[ "$prev" == "--body-file" ]] && cp "$a" "$GH_LOG.created.md"
    prev="$a"
  done
  printf '%s\n' 'https://github.com/acme/demo/issues/1#issuecomment-1'
  exit 0
fi
if [[ "$1" == "api" && "$2" == "--method" && "$3" == "PATCH" ]]; then
  for a in "$@"; do
    [[ "$a" == body=@* ]] && cp "${a#body=@}" "$GH_LOG.patched.md"
  done
  printf '%s\n' '{}'
  exit 0
fi
echo "Unexpected gh invocation: $*" >&2
exit 9
MOCK_GH
chmod +x "$TMP/gh"

for existing in 0 1; do
  : > "$TMP/summary.md"
  GH_LOG="$TMP/gh-${existing}.log" GH_EXISTING="$existing" \
  PATH="$TMP:$PATH" \
  INPUT_API_URL="https://ditto.invalid" \
  INPUT_GITHUB_TOKEN="test-token" \
  INPUT_FAIL_ON="none" \
  INPUT_COMMENT="true" \
  GITHUB_EVENT_PATH="$TMP/event.json" \
  GITHUB_STEP_SUMMARY="$TMP/summary.md" \
  DITTO_MOCK_FINDINGS_FILE="$FIXTURE" \
    bash "$GUARD_SH" > "$TMP/comment-run.log" 2>&1 || fail "guard.sh failed with COMMENT=true (GH_EXISTING=$existing)"
  diff -u "$EXPECTED_REPORT" "$TMP/summary.md" || fail "job summary mismatch with COMMENT=true (GH_EXISTING=$existing)"
  if [[ "$existing" == "0" ]]; then
    diff -u "$EXPECTED_REPORT" "$TMP/gh-0.log.created.md" || fail "created sticky comment body mismatch"
  else
    diff -u "$EXPECTED_REPORT" "$TMP/gh-1.log.patched.md" || fail "updated sticky comment body mismatch"
  fi
done

echo "PASS: all guard.sh proven-divergence / proven-duplicate / suppression checks passed."
