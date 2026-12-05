#!/usr/bin/env bash
# make demo — the three outcomes that matter, against a mock Jira, with no
# accounts. Everything below runs this repo's real code: the preflight's
# positive control, the progress log, and the runner's outcome classifier.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'kill "$MOCK" 2>/dev/null; wait "$MOCK" 2>/dev/null; rm -rf "$TMP"' EXIT
python3 "$ROOT/scripts/demo/mock-jira.py" "$TMP/port" & MOCK=$!
for _ in $(seq 50); do [ -s "$TMP/port" ] && break; sleep 0.1; done
[ -s "$TMP/port" ] || { echo "mock Jira did not start" >&2; exit 1; }

# Only what the demo needs. ENV_FILE points at nothing, so a real .env in this
# checkout is never read and nothing leaves this machine.
PORT="$(cat "$TMP/port")"
export ENV_FILE="$TMP/no-env" JIRA_SITE="http://127.0.0.1:$PORT" JIRA_EMAIL=demo@example.com
export DESK_PROJECT=DESK JIRA_JSM_PROJECTS=DESK PLATFORM_BASE='' SHELL_TIER_HOST=
B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'
step () { printf '\n%s── %s ──%s\n' "$B" "$1" "$N"; }

step "1. Blind: the token is wrong, and Jira still answers 200 with an empty list"
JIRA_API_TOKEN=wrong-token "$ROOT/ops/queue/preflight.sh" | grep '^tracker:'
echo "${R}→ the sweep would have reported \"nothing to do\". The positive control refuses to.${N}"

step "2. Sighted: the right token, so 'every ticket in the project' is non-empty"
export JIRA_API_TOKEN=demo-token
"$ROOT/ops/queue/preflight.sh" | grep '^tracker:'

# The runner's own classifier, sourced, with its real inputs.
. "$ROOT/ops/agent/outcome.sh"
say () { echo "  runner: $*"; }
result () { printf '  outcome: %s%s%s  (%s)\n' "$B" "$1" "$N" "$3"; }
tracker () { "$ROOT/ops/tracker/tracker" "$@"; }
export TICKET=DESK-1 CLAIMABLE_STATUSES="Waiting for support"
export AGENT_PARTIAL_FILE="$TMP/partial"

step "3. The agent says \"done\" and logged the write it made"
export AGENT_PROGRESS_FILE="$TMP/progress-a"
"$ROOT/ops/agent/progress.sh" "WROTE DESK-1 banner swapped — re-read live, matches" >/dev/null
echo "  agent:  Done! Banner swapped."
outcome_after_clean_exit
echo "${G}→ ok: there is evidence to check.${N}"

step "4. The agent says \"done\" and logged nothing"
export AGENT_PROGRESS_FILE="$TMP/progress-b"
echo "  agent:  Done! Banner swapped."
outcome_after_clean_exit
echo "${Y}→ unverified: same words, no evidence. The runner flags it for a human.${N}"

printf '\n%sThe agent wrote the same summary twice. The runner, not the model, decided which one to believe.%s\n' "$B" "$N"
