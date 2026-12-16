#!/usr/bin/env bash
# SKILL.md §1 as a tool: prove each write channel before touching a ticket.
#
#   ops/queue/preflight.sh            # human-readable
#   ops/queue/preflight.sh --json     # {"tracker":true,"platform":true,"shell":false,…}
#
# THE JOB THIS DOES THAT PROSE COULD NOT: it REFUSES to report a healthy Jira on
# an empty result. A search with dead credentials returns parseable JSON with an
# empty `issues` list — not a 401 — so "credentials broken" and "nothing found"
# are the same bytes. That cost one run a sweep which printed "(none)" while two
# tickets sat stale, one at 219 days. So Jira is only green when an UNFILTERED
# project query returns a NON-ZERO count: a positive control, the one thing that
# distinguishes the two. Load-bearing; see docs/PRIOR-ART.md §1, §2.
#
# Exit 0 = Jira is live, you may proceed. Exit 1 = STOP; without Jira nothing
# can run or report. A false shell tier is a SUPPORTED state, not a blocker.
set -uo pipefail

# Reject an unknown argument instead of running as if it were not there: a
# helper that prints a clean, correct report for `--bogus` tells the caller its
# flag was understood (docs/TOOLING.md §4).
for a in "$@"; do
  case "$a" in
    --json|--human|-h|--help) ;;
    *) echo "unknown argument: $a" >&2
       echo "usage: preflight.sh [--json]" >&2; exit 2 ;;
  esac
done

# ROOT from this script's own location, never $PWD — every `cd` into a
# submodule orphans a relative `. ./.env`, and the call then runs
# unauthenticated (docs/TOOLING.md §1).
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/lib/envfile.sh"
[ -f "$ROOT/ops/agent/config.sh" ] && . "$ROOT/ops/agent/config.sh"

JSON=0; [ "${1:-}" = "--json" ] && JSON=1
say() { [ "$JSON" = 0 ] && echo "$@"; return 0; }

# ── Tracker, with a positive control ──────────────────────────────────────────
# `tracker count` asks for every ticket in the desk project, unfiltered. Zero is
# never a real answer for a desk in use: it means the credentials reach the
# system without SEEING it (Jira, for one, answers that with 200 and an empty
# list), so every sweep this run would report "nothing to do" while blind.
JIRA=false
N="$("$ROOT/ops/tracker/tracker" count 2>/dev/null)" || :   # blind exits 3 but still prints 0
case "$N" in
  ''|*[!0-9]*) JIRA_WHY="tracker count failed (credentials, network, or adapter) — nothing can run or report" ;;
  0) JIRA_WHY="positive control FAILED — the desk project returned 0 tickets. Treat every sweep as UNRUN, not empty." ;;
  *) JIRA=true; JIRA_WHY="positive control passed ($N visible)" ;;
esac
say "tracker:  $JIRA  ($JIRA_WHY)"

# ── Platform REST ─────────────────────────────────────────────────────────────
# PLATFORM_PROBE_PATH must be a cheap authenticated read that returns a real
# HTTP status (e.g. /v1/users/me). The runner self-test depends on being able to
# tell "the site answered non-200" (an outage) from "our helper produced no
# status at all" (our bug) — see ops/platform/README.md.
PLAT=false PLAT_WHY=
PROBE="${PLATFORM_PROBE_PATH:-/v1/users/me}"
PLAT_OUT="$("$ROOT/ops/platform/api.sh" GET "$PROBE" 2>/dev/null | tail -1)"
PLAT_CODE="$(grep -oE '[0-9]{3}$' <<<"$PLAT_OUT" || true)"
if [ "${PLAT_CODE:-}" = "200" ]; then
  PLAT=true; PLAT_WHY="HTTP 200"
elif [ -z "${PLAT_CODE:-}" ]; then
  PLAT_WHY="NO HTTP STATUS — the helper died before the network. That is a defect here, not an outage."
else
  PLAT_WHY="HTTP $PLAT_CODE — internal-comment the blocker, assign the human, move to the holding status. Do NOT open an interactive credential store or a browser."
fi
say "platform: $PLAT  ($PLAT_WHY)"

# ── Shell tier (optional) ─────────────────────────────────────────────────────
# BatchMode=yes suppresses an interactive credential agent's approval prompt, so
# it reports failure while the real command works. A false therefore has to be
# retried WITHOUT BatchMode before the tier is called down — but only with an
# operator present.
SHELL_OK=false SHELL_WHY="no SHELL_TIER_HOST configured — REST-only by design"
H="${SHELL_TIER_HOST:-}"

# ssh_probe SECONDS ARGS… — ssh under a hard WALL-CLOCK bound.
#
# ConnectTimeout does NOT bound this, and that is the point: the hang is in
# AUTH, not connect. A credential agent whose socket EXISTS but is locked blocks
# ~60s before reporting failure, so two probes cost 122s — past the ~2-minute
# ceiling on an agent's Bash call. Preflight was then killed and §1 could not
# complete AT ALL, for any run. A probe that cannot finish inside the caller's
# own budget is not a probe.
#
# 40s because a PASSING BatchMode probe can take ~26s (the agent really is in
# the signing path), so a tighter bound would report the tier down on a WORKING
# channel — the exact mistake the note above warns about. The env override
# exists so the test suite can prove the bound FIRES, and so a slower host can
# raise it without an edit.
ssh_probe () {
  local lim="${SSH_PROBE_TIMEOUT:-$1}"; shift
  # `set -m` puts the probe in its OWN process group so the kill reaches its
  # children too. Killing the leader alone is NOT enough and the failure is
  # silent: the caller pipes into `grep`, and an orphaned grandchild still
  # holding stdout keeps that pipe open, so grep blocks forever on EOF and the
  # "bounded" probe hangs exactly as long as the unbounded one.
  set -m
  ssh "$@" 2>/dev/null & local p=$!
  set +m
  # stdout too: killing $w leaves its `sleep` behind, and a sleep holding the
  # caller's $( ) open made every PASSING probe take the full limit.
  ( sleep "$lim"; kill -TERM "-$p" || kill -TERM "$p" ) >/dev/null 2>&1 & local w=$!
  # The brace-group redirect is not decoration: the SHELL prints
  # "Terminated: 15" when it reaps a killed background job, and that line lands
  # in the agent's tool result where it reads as an error from the probe itself.
  local rc; { wait "$p"; rc=$?; } 2>/dev/null
  kill "$w" 2>/dev/null; { wait "$w"; } 2>/dev/null
  return "$rc"
}

if [ -n "$H" ]; then
  if [[ $(ssh_probe 40 -o BatchMode=yes -o ConnectTimeout=10 "$H" 'echo SSH_OK') == *SSH_OK* ]]; then
    SHELL_OK=true; SHELL_WHY="BatchMode probe passed"
  elif [ "${AGENT_UNATTENDED:-0}" = 1 ]; then
    # The retry exists so an interactive credential agent can show its approval
    # prompt. A prompt needs a human, and the autonomous rule is "never block on
    # an interactive store" — so unattended this is time spent on a channel the
    # run is not permitted to use. Report the tier down instead of waiting.
    SHELL_WHY="BatchMode failed; the non-BatchMode retry is skipped unattended (it exists for an approval prompt, which needs an operator). REST covers fields and status, NOT deep writes or the purge"
  elif [[ $(ssh_probe 40 -o ConnectTimeout=20 "$H" 'echo SSH_OK') == *SSH_OK* ]]; then
    SHELL_OK=true; SHELL_WHY="passed on the non-BatchMode retry (credential agent in play)"
  else
    SHELL_WHY="unavailable — REST covers fields and status, NOT deep writes or the site-wide purge"
  fi
fi
say "shell:    $SHELL_OK  ($SHELL_WHY)"

if [ "$JIRA" != true ]; then
  say "STOP: without Jira nothing in this flow can run or report."
fi

if [ "$JSON" = 1 ]; then
  python3 -c 'import json,sys
j,p,s = sys.argv[1:4]
print(json.dumps({
  "tracker": j=="true",  "tracker_why": sys.argv[4],
  "platform": p=="true", "platform_why": sys.argv[5],
  "shell": s=="true",    "shell_why": sys.argv[6],
  "may_proceed": j=="true",
}, indent=2))' "$JIRA" "$PLAT" "$SHELL_OK" "$JIRA_WHY" "$PLAT_WHY" "$SHELL_WHY"
fi
[ "$JIRA" = true ] || exit 1
exit 0
