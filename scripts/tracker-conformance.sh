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

# jira: the real adapter against the mock.
python3 "$ROOT/scripts/demo/mock-jira.py" "$TMP/port" & MOCK=$!
for _ in $(seq 50); do [ -s "$TMP/port" ] && break; sleep 0.1; done
TRACKER=jira JIRA_SITE="http://127.0.0.1:$(cat "$TMP/port")" JIRA_EMAIL=demo@example.com \
  JIRA_API_TOKEN=demo-token JIRA_DELIVERY_PROJECT=DELIV CONFORMANCE_KEY=DESK-1 \
  "$ROOT/ops/tracker/conformance.sh" || rc=1
exit "$rc"
