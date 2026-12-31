#!/usr/bin/env bash
# make tracker-test: the contract against every shipped adapter, no accounts.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; MOCK=; HMOCK=
trap '{ kill $MOCK $HMOCK; wait $MOCK $HMOCK; } 2>/dev/null; rm -rf "$TMP"' EXIT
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

# hubspot: the real adapter against its mock.
python3 "$ROOT/scripts/demo/mock-hubspot.py" "$TMP/hport" & HMOCK=$!
for _ in $(seq 50); do [ -s "$TMP/hport" ] && break; sleep 0.1; done
export HUBSPOT_API; HUBSPOT_API="http://127.0.0.1:$(cat "$TMP/hport")"
export TRACKER=hubspot HUBSPOT_TOKEN=demo-token HUBSPOT_USER_ID=501 HUBSPOT_PIPELINE=0 HUBSPOT_ESCALATION_PIPELINE=7
CONFORMANCE_KEY=DESK-10000000001 "$ROOT/ops/tracker/conformance.sh" || rc=1
# ...and what the contract test cannot ask, because only HubSpot has it.
T="$ROOT/ops/tracker/tracker"; n=0
try () {  # try ok|refused <what> <text> <command...>: must end that way AND say the text
  local end="$1" what="$2" text="$3" got=ok out; shift 3; n=$((n+1))
  out="$("$@" 2>&1)" || got=refused
  [ "$got" = "$end" ] && grep -qF -- "$text" <<<"$out" || { echo "FAIL hubspot: $what ($got: $out)"; rc=1; }
}
say () { printf '%s\n\n— The crew\n' "$2" | "$T" comment "$1" public; }
try refused "a phone ticket has nobody to reply to in the inbox" "NOTHING was sent" say DESK-10000000002 "We called back."
"$T" comment DESK-10000000002 internal <<<"a <b> & c" || rc=1
try ok "a phone ticket still takes an internal note, text intact" '"body": "a <b> & c"' "$T" comments DESK-10000000002
try ok "a call on the ticket is read, notes and all" '"body": "[Inbound phone call] Answered: A Client\nWants the banner back.\nCall after 3."' "$T" comments DESK-10000000002
try ok "a call is not the bot speaking, even one the bot logged" '"author": "call-30000000001"' "$T" comments DESK-10000000002
try ok "a cut-off email is read in full" "Please swap, in full" "$T" comments DESK-10000000001
try refused "a reply that bounced is a failure" "failed to deliver" say DESK-10000000001 "BOUNCE"
try refused "a ticket outside the desk pipeline is refused" "not in the DESK pipeline" "$T" comments DESK-10000000003
try refused "a desk ticket is not an escalation" "not in the DELIV pipeline" "$T" comments DELIV-10000000001
try refused "a misspelt stage is an error, not an idle desk" "must name stages" env CLAIMABLE_STATUSES=Nwe "$T" claimable
try refused "a bad token is an error" "HTTP 401" env HUBSPOT_TOKEN=wrong "$T" count
ALL="$("$T" comments DESK-10000000001)"
n=$((n+1)); [ -n "$ALL" ] && ! grep -q "SOMEBODY ELSE" <<<"$ALL" || { echo "FAIL hubspot: read another customer's thread"; rc=1; }
n=$((n+1)); [ "$(curl -s -H 'Authorization: Bearer demo-token' "$HUBSPOT_API/conversations/conversations/2026-09/threads/t2/messages" | grep -o '"id"' | wc -l | tr -d ' ')" = 1 ] \
  || { echo "FAIL hubspot: wrote to another customer's thread"; rc=1; }
n=$((n+1)); [ "$(grep -c '"body": "conformance"' <<<"$ALL")" = 1 ] || { echo "FAIL hubspot: link-url twice should leave one note"; rc=1; }
say DESK-10000000004 "Thanks both." || rc=1
SENT="$(curl -s -H 'Authorization: Bearer demo-token' "$HUBSPOT_API/conversations/conversations/2026-09/threads/t3/messages?after=2")"
n=$((n+1)); grep -q '"recipients": .*client302@' <<<"$SENT" || { echo "FAIL hubspot: a reply must go to whoever wrote last"; rc=1; }
# Every gate a key passes on its way to the agent must take a key this long.
for f in tracker/tracker agent/lambda-run.sh agent/entrypoint.sh agent/dispatch.py queue/triage.py; do
  n=$((n+1)); grep -Eq '\[0-9\]\{+1,19\}+\$' "$ROOT/ops/$f" || { echo "FAIL ops/$f refuses a HubSpot-length key"; rc=1; }
done
echo "hubspot specifics: $n cases"
exit "$rc"
