#!/usr/bin/env bash
# make tracker-test: the contract against both shipped adapters, no accounts.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; MOCK=
trap '[ -n "$MOCK" ] && { kill "$MOCK"; wait "$MOCK"; } 2>/dev/null; rm -rf "$TMP"' EXIT
export ENV_FILE="$TMP/no-env" DESK_PROJECT=DESK JIRA_JSM_PROJECTS=DESK
rc=0

# files: seed one desk ticket and a workflow.
mkdir -p "$TMP/files"
cat > "$TMP/files/_workflow.json" <<'J'
{"Waiting for support": ["In progress", "Waiting for customer"], "In progress": ["Resolved", "Waiting for support"], "Waiting for customer": ["Waiting for support"], "Resolved": ["Waiting for support"]}
J
cat > "$TMP/files/DESK-1.json" <<'J'
{"key": "DESK-1", "type": "Routine Update", "project": "DESK", "summary": "swap the banner", "description": "Please swap it.", "status": "Waiting for support", "assignee": null, "reporter": "client-1", "participants": ["client-1"], "created": "2026-01-01T00:00:00+00:00", "updated": "2026-01-01T00:00:00+00:00", "comments": []}
J
TRACKER=files TRACKER_FILES_DIR="$TMP/files" ESCALATION_PROJECT=DELIV CONFORMANCE_KEY=DESK-1 \
  "$ROOT/ops/tracker/conformance.sh" || rc=1

# Blind is a refusal, not an empty answer: an empty desk must exit 3 on every
# verb that reads the queue.
mkdir -p "$TMP/empty"
for v in count claimable "recent 14"; do
  # shellcheck disable=SC2086
  TRACKER=files TRACKER_FILES_DIR="$TMP/empty" CLAIMABLE_STATUSES=x "$ROOT/ops/tracker/tracker" $v >/dev/null 2>&1
  [ $? = 3 ] || { echo "FAIL blind '$v' should exit 3"; rc=1; }
done
# ...and the runner must ask before it sweeps or picks (it cannot run here: it
# needs the image, so this pins the order instead).
R="$ROOT/ops/agent/lambda-run.sh"
line () { grep -n -m1 -- "$1" "$R" | cut -d: -f1; }
[ "$(line '^tracker count >/dev/null')" -lt "$(line 'sweep mode — queue-wide pass')" ] \
  && [ "$(line '^tracker count >/dev/null')" -lt "$(line 'tracker claimable')" ] \
  || { echo "FAIL runner must run the positive control before sweeping or picking"; rc=1; }
# A purge takes one URL and nothing else.
"$ROOT/ops/platform/purge.sh" --dry-run >/dev/null 2>&1; [ $? = 2 ] || { echo "FAIL purge.sh --dry-run should exit 2"; rc=1; }
[ "$rc" = 0 ] && echo "blind refusals: ok (5 cases)"

# jira: the real adapter against the mock.
python3 "$ROOT/scripts/demo/mock-jira.py" "$TMP/port" & MOCK=$!
for _ in $(seq 50); do [ -s "$TMP/port" ] && break; sleep 0.1; done
TRACKER=jira JIRA_SITE="http://127.0.0.1:$(cat "$TMP/port")" JIRA_EMAIL=demo@example.com \
  JIRA_API_TOKEN=demo-token JIRA_DELIVERY_PROJECT=DELIV CONFORMANCE_KEY=DESK-1 \
  "$ROOT/ops/tracker/conformance.sh" || rc=1
exit "$rc"
