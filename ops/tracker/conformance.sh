#!/usr/bin/env bash
# Does an adapter honour the tracker contract? Runs every verb THROUGH the
# policy front, success paths and failure paths both.
#
#   TRACKER=<name> CONFORMANCE_KEY=<sandbox desk ticket> ops/tracker/conformance.sh
#
# ⚠️ It WRITES: comments (internal and public), a transition, an assignment, an
# escalation and a link. Point it at a sandbox ticket, never a real client's.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$ROOT/ops/tracker/tracker"
K="${CONFORMANCE_KEY:?set CONFORMANCE_KEY to a sandbox desk ticket}"
SIGN="${CREW_SIGNOFF:-— The crew}"
pass=0 fail=0
ok ()  { pass=$((pass+1)); }
bad () { echo "FAIL ${TRACKER:-jira}: $*"; fail=$((fail+1)); }
check () { local what="$1"; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$what"; fi; }
refuses () { local what="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$what (should have failed)"; else ok; fi; }
json () { python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }

BOT="$("$T" whoami)" && [ -n "$BOT" ] && ok || bad "whoami"
N="$("$T" count)"; [[ ${N:-0} =~ ^[0-9]+$ ]] && [ "${N:-0}" -ge 1 ] && ok || bad "count >= 1 (got '${N:-}')"
"$T" get "$K" | json 'assert {"key","type","project","summary","description","status","assignee","reporter","participants","created","updated"} <= set(d), d; assert isinstance(d["participants"], list)' && ok || bad "get: fields"
refuses "get on a missing key" "$T" get "${K%%-*}-9999999"

C0="$("$T" comments "$K" | json 'print(len(d))')"
"$T" comment "$K" internal <<<"conformance internal note" && ok || bad "comment internal"
"$T" comments "$K" | BOT="$BOT" json 'import os; c=d[-1]; assert c["public"] is False and c["author"]==os.environ["BOT"] and "conformance internal" in c["body"], c' && ok || bad "comments: internal note reads back as internal, by the bot"
printf 'We checked this for you.\n\n%s\n' "$SIGN" | "$T" comment "$K" public && ok || bad "comment public"
"$T" comments "$K" | json 'assert d[-1]["public"] is True, d[-1]' && ok || bad "comments: public reply reads back as public"
C1="$("$T" comments "$K" | json 'print(len(d))')"
refuses "voice gate: first-person public comment" bash -c "printf 'I fixed it.\n\n%s\n' '$SIGN' | '$T' comment '$K' public"
refuses "visibility must be explicit" bash -c "echo hi | '$T' comment '$K'"
refuses "a body path is not a body" "$T" comment "$K" internal /etc/hosts
[ "$("$T" comments "$K" | json 'print(len(d))')" = "$C1" ] && ok || bad "a refused comment must not post"
[ "$C1" = "$((C0 + 2))" ] && ok || bad "exactly two comments posted (had $C0, now $C1)"

S0="$("$T" status "$K")"
NEXT="$("$T" transitions "$K" | head -1)"; [ -n "$NEXT" ] && ok || bad "transitions: at least one legal move"
refuses "illegal transition" "$T" transition "$K" "Not A Real Status"
[ "$("$T" status "$K")" = "$S0" ] && ok || bad "an illegal transition must not move the ticket"
check "transition by name, any case" "$T" transition "$K" "$(tr '[:upper:]' '[:lower:]' <<<"$NEXT")"
[ "$("$T" status "$K")" = "$NEXT" ] && ok || bad "status after transition"

check "assign to the bot" "$T" assign "$K" "$BOT"
grep -qx "$K" <<<"$(CLAIMABLE_STATUSES="$NEXT" "$T" claimable)" && ok || bad "claimable lists an assigned ticket in a claimable status"
grep -qx "$K" <<<"$("$T" recent 1 | cut -f1)" && ok || bad "recent 1 lists a ticket just updated"

NEW="$("$T" escalate "$K" Task "Conformance escalation" <<<"Escalated by the conformance test.")" && [ -n "$NEW" ] && ok || bad "escalate"
[ -n "${NEW:-}" ] && { check "get the escalated item" "$T" get "$NEW"; }
check "link-url" "$T" link-url "$K" "https://example.com/conformance" "conformance"
check "link-url again (idempotent)" "$T" link-url "$K" "https://example.com/conformance" "conformance"
refuses "unknown verb" "$T" frobnicate "$K"
refuses "unknown flag" "$T" get "$K" --json

echo "${TRACKER:-jira}: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
