#!/usr/bin/env bash
# Custom-runtime bootstrap. Polls the Runtime API and hands each invocation to
# lambda-run.sh.
#
# ponytail: ~40 lines of curl instead of the vendor's runtime interface client.
# The RIC is a native module that would drag a C++ toolchain into the image, and
# the alternative — switching to the vendor's base image — would lose the base
# OS parity that makes the platform CLI behave the same here as on a laptop. The
# Runtime API is three HTTP calls; this is the cheaper side of that trade. Swap
# in the RIC only if this ever needs streaming responses or extensions.
set -uo pipefail

API="http://${AWS_LAMBDA_RUNTIME_API}/2018-06-01/runtime"
HDRS=/tmp/rt-headers
export HOME="${HOME:-/tmp}"

fail_init () {
  echo "::error:: init failed: $1" >&2
  curl -sS -X POST "$API/init/error" \
    -H 'Lambda-Runtime-Function-Error-Type: Runtime.InitError' \
    -d "{\"errorType\":\"InitError\",\"errorMessage\":$(printf '%s' "$1" | jq -Rs .)}" >/dev/null
  exit 1
}

# Fail at INIT, loudly, rather than discovering a missing piece mid-ticket.
command -v claude >/dev/null || fail_init "claude CLI not on PATH"
[ -d /repo/.claude/skills/ticket-queue ] || fail_init "/repo/.claude/skills/ticket-queue missing from the image"

while true; do
  # Blocks until there is work. A non-2xx here means the runtime is going away.
  EVENT="$(curl -sS -LD "$HDRS" "$API/invocation/next")" || { sleep 1; continue; }
  REQ_ID="$(awk 'tolower($1)=="lambda-runtime-aws-request-id:"{print $2}' "$HDRS" | tr -d '\r')"
  [ -n "$REQ_ID" ] || continue

  # The deadline comes from the platform itself, so the work budget tracks the
  # function's configured timeout automatically — no second place to keep in sync.
  DEADLINE_MS="$(awk 'tolower($1)=="lambda-runtime-deadline-ms:"{print $2}' "$HDRS" | tr -d '\r')"
  export AGENT_DEADLINE_MS="${DEADLINE_MS:-0}"

  # tee, not capture: the agent's narration IS the log, and the response is only
  # the status object on the last line. Capturing into a variable would make
  # every successful run invisible.
  LOG=/tmp/run-$REQ_ID.log
  set -o pipefail
  /usr/local/bin/lambda-run.sh "$EVENT" 2>&1 | tee "$LOG"
  RC=${PIPESTATUS[0]}
  set +o pipefail

  if [ "$RC" -eq 0 ]; then
    tail -1 "$LOG" \
      | curl -sS -X POST "$API/invocation/$REQ_ID/response" --data-binary @- >/dev/null
  else
    curl -sS -X POST "$API/invocation/$REQ_ID/error" \
      -H 'Lambda-Runtime-Function-Error-Type: Runtime.HandlerError' \
      -d "{\"errorType\":\"HandlerError\",\"errorMessage\":$(tail -5 "$LOG" | jq -Rs .)}" >/dev/null
  fi
  rm -f "$LOG"
done
