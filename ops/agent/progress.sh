#!/usr/bin/env bash
# The agent's clock and progress log, as ONE allow-listed tool.
#
#   ops/agent/progress.sh --clock                  phase + seconds left
#   ops/agent/progress.sh "WROTE 123 publish — verified live"
#   ops/agent/progress.sh --show                   what has been logged so far
#   ops/agent/progress.sh --partial "items 4-7 remain: …"   stop on purpose
#
# WHY A SCRIPT AND NOT `echo … >> "$FILE"`: the unattended runner's Bash allow
# list (ops/agent/claude-settings.json) has no echo/printf, and a denied command
# under `claude -p` simply fails — so the log would silently never be written.
# Widening the allow list to `echo` with redirects outside the repo is a far
# bigger grant than one path that can only append to one file.
#
# The runner posts this file in the internal note if the run is killed, so the
# next run can trust what is listed instead of re-checking all of it.
set -uo pipefail

FILE="${AGENT_PROGRESS_FILE:-}"
NOW="$(date +%s)"

clock () {
  # Fall back to the platform's own deadline when the runner did not export an
  # epoch. One sweep run had the platform deadline (~13 min left) but no
  # exported epoch, and this printed "no clock" — the failure direction that
  # gets a run killed mid-write. Only a run with NEITHER is interactive.
  if [ -z "${AGENT_DEADLINE_EPOCH:-}" ] && [ "${AGENT_DEADLINE_MS:-0}" -gt 0 ] 2>/dev/null; then
    AGENT_DEADLINE_EPOCH=$(( AGENT_DEADLINE_MS / 1000 ))
  fi
  if [ -z "${AGENT_DEADLINE_EPOCH:-}" ]; then
    echo "no clock: interactive run (AGENT_DEADLINE_EPOCH and AGENT_DEADLINE_MS unset) — no deadline applies"
    return 0
  fi
  local left=$(( AGENT_DEADLINE_EPOCH - NOW ))
  local wrap=$(( ${AGENT_WRAPUP_EPOCH:-$AGENT_DEADLINE_EPOCH} - NOW ))
  local soft=$(( ${AGENT_SOFT_DEADLINE_EPOCH:-$AGENT_DEADLINE_EPOCH} - NOW ))
  local phase=work
  if   [ "$wrap" -le 0 ]; then phase="WRAP-UP — only verify, purge, reply, transition, then the knowledge note if it fits"
  elif [ "$soft" -le 0 ]; then phase="finish-current — do not START a new item"
  fi
  echo "phase: $phase | killed in ${left}s | wrap-up in ${wrap}s | soft deadline in ${soft}s"
}

# TOOLING rule 13: anything with a branch in it gets a --selftest. This one
# covers the marking rule below, by driving the REAL script end to end rather
# than a copy of its regex.
selftest () {
  local tmp rc=0 got
  tmp="$(mktemp)"
  _c () {  # _c <want-marked 0|1> <args…>
    local want="$1"; shift
    : > "$tmp"
    AGENT_PROGRESS_FILE="$tmp" AGENT_DEADLINE_EPOCH="" "$0" "$@" >/dev/null 2>&1
    got=0; grep -q 'UNVERIFIABLE' "$tmp" && got=1
    [ "$got" = "$want" ] || { echo "  FAIL (marked=$got want=$want): $*"; rc=1; }
  }
  _c 0 "wrote post 119257 title swapped — verified live"
  _c 0 "replied publicly on DESK-1042"
  _c 0 "purged https://example.test/events/x"
  _c 1 "did the thing"
  _c 1 "finished item three of seven"
  _c 1 "updated the page"
  rm -f "$tmp"
  if [ "$rc" = 0 ]; then echo "PASS: progress.sh marking (6 cases)"; else echo "progress.sh SELFTEST FAILED"; fi
  return "$rc"
}

case "${1:-}" in
  --selftest) selftest; exit $? ;;
  --clock) clock; exit 0 ;;
  --partial)
    shift
    [ -n "${AGENT_PARTIAL_FILE:-}" ] || { echo "no AGENT_PARTIAL_FILE (interactive run) — nothing to declare"; exit 0; }
    [ -n "${1:-}" ] || { echo "usage: progress --partial \"what remains\"" >&2; exit 2; }
    printf '%s\n' "$*" > "$AGENT_PARTIAL_FILE"
    echo "partial declared; hand the ticket back to a claimable status, then exit"
    exit 0 ;;
  --show)
    if [ -n "$FILE" ] && [ -s "$FILE" ]; then cat "$FILE"; else echo "(progress log empty)"; fi
    exit 0 ;;
  ""|-h|--help)
    echo 'usage: progress "<what was done, with ids>" | --clock | --show | --partial "<what remains>"' >&2
    exit 2 ;;
  -*)
    echo "unknown flag: $1 (expected --clock, --show, --partial or --selftest)" >&2
    exit 2 ;;
esac

if [ -z "$FILE" ]; then
  # Interactive run: nothing to post on a kill, so nothing to keep. Not an error.
  echo "no AGENT_PROGRESS_FILE (interactive run) — not logged; carry on"
  exit 0
fi

# ONE LINE per call, whatever was passed: newlines would break the head/tail
# trimming the runner does when it posts the log.
LINE="$(printf '%s ' "$@" | tr '\n\r' '  ' | sed 's/ *$//')"

# A line the next run cannot RE-CHECK is nearly worthless. Models are ~5-11%
# accurate about their own state MID-TASK, against 87-99% before starting and
# after finishing (docs/PRIOR-ART.md §3) — and mid-task is exactly when this log
# is written. A line carrying an identifier (a record id, a ticket key, a URL)
# can be verified in one call; prose cannot.
#
# MARKED, not refused. Refusing it would leave the log empty, and an empty log
# is the failure this file exists to prevent — the opposite of the argument
# refusals in the write helpers, where refusing protects a write. Here refusing
# would destroy the only evidence a killed run leaves behind.
if ! grep -qE '([0-9]{3,}|[A-Z]{2,}-[0-9]+|https?://)' <<<"$LINE"; then
  LINE="UNVERIFIABLE: $LINE"
  echo "logged, but with no id/key/URL the next run cannot confirm it — add one" >&2
fi

printf '%s %s\n' "$(date -u +%H:%M:%S)" "$LINE" >> "$FILE"
# Answer with the clock every time: the agent logs right after a write, which is
# exactly when it should be deciding whether to start the next thing.
clock
