#!/usr/bin/env bash
# ONE invocation = ONE ticket.
#
# The platform ceiling is 15 minutes and a single ticket already runs ~20 tool
# calls, so draining the queue in one invocation is not on the table. Each tick
# takes the oldest claimable ticket and stops. At a 15-minute cadence the queue
# drains 4 tickets/hour, far above a real desk's volume.
#
# Event payload (all optional):
#   {"ticket":"DESK-123"}   process exactly this one
#   {"ticket":…,"force":true}  bypass the retry guard (a human retry)
#   {"sweep":true}          the queue-wide pass
#   {"selftest":true}       preflight only — claims nothing, writes nothing
#   {}                      the oldest claimable ticket
#
# Prints human-readable progress to stdout and a single-line JSON status as its
# LAST line, which the bootstrap returns as the response.
set -uo pipefail

export HOME=/tmp
export AGENT_SKIP_PULL=1
EVENT="${1:-\{\}}"
ROOT=/repo
. "$ROOT/ops/agent/config.sh"

say () { echo "$(date -u +%FT%TZ) $*"; }

# The result object is the ONLY place three facts reach a human:
#   auth      which Claude credential paid. Set in ONE place so no exit path can
#             omit it — a fallback that has quietly become permanent is
#             otherwise free to run forever, since the platform's own report
#             line carries duration and memory but never tokens or billing.
#   can_push  entrypoint.sh's PROBED answer to "may this run save what it
#             learns" — write on the repo, not merely a token being present.
#   usage     token spend, written turn by turn by stream-log.py, so it is
#             present even when the run was KILLED (then "complete":false).
# "" / null for auth and usage means the agent never started.
usage_json () { local u; u="$(jq -c . "${AGENT_USAGE_FILE:-/tmp/agent-usage.json}" 2>/dev/null)"; printf '%s' "${u:-null}"; }
result () { printf '{"status":%s,"ticket":%s,"auth":%s,"can_push":%s,"usage":%s,"detail":%s}\n' \
  "$(printf '%s' "$1" | jq -Rs .)" "$(printf '%s' "${2:-}" | jq -Rs .)" \
  "$(printf '%s' "$(cat /tmp/agent-auth 2>/dev/null || true)" | jq -Rs .)" \
  "$(printf '%s' "$(cat /tmp/agent-can-push 2>/dev/null || true)" | jq -Rs .)" \
  "$(usage_json)" \
  "$(printf '%s' "${3:-}" | jq -Rs .)"; }

# Warm containers reuse /tmp, so a stale value here would report the PREVIOUS
# run's credential, spend or progress as this one's.
export AGENT_USAGE_FILE=/tmp/agent-usage.json
export AGENT_PROGRESS_FILE=/tmp/agent-progress
rm -f /tmp/agent-auth /tmp/agent-can-push "$AGENT_USAGE_FILE" "$AGENT_PROGRESS_FILE"

# ── Credentials ───────────────────────────────────────────────────────────────
# Fetched EVERY invocation straight into this shell's environment. Never written
# to a file: the agent runs as the same user and can read anything under /tmp,
# so a cache there is a copy of every secret handed to the model. One SSM round
# trip per run is the price. See SECURITY.md for what the environment still
# exposes and how the hook in ops/agent/claude-settings.json narrows it.
#
# REQUIRED vs OPTIONAL is a real distinction: an absent optional name must
# DEGRADE the run, never fail it. The image bakes the NAME LIST, not the values,
# so adding, rotating or retiring one needs no redeploy.
rm -f /tmp/agent-creds.env   # left behind by older images that cached here
say "fetching credentials from the secret store"
CREDS="$(SECRET_PREFIX="$SECRET_PREFIX" TRACKER="${TRACKER:-jira}" AGENT_GITHUB_REPO="${AGENT_GITHUB_REPO:-}" PYTHONPATH="$ROOT/ops/agent" python3 - <<'PY'
import boto3, os, sys
p = os.environ["SECRET_PREFIX"].rstrip("/")
ssm = boto3.client("ssm", region_name=os.environ.get("AWS_REGION", "us-west-2"))
# Only the tracker in use: one install must not need another system's token.
TRACKERS = {
    "jira": {
        f"{p}/jira/site":          "JIRA_SITE",
        f"{p}/jira/email":         "JIRA_EMAIL",
        f"{p}/jira/api-token":     "JIRA_API_TOKEN",
    },
    "hubspot": {f"{p}/hubspot/token": "HUBSPOT_TOKEN"},
}
REQUIRED = {
    **TRACKERS.get(os.environ.get("TRACKER", "jira"), {}),
    f"{p}/platform/user":          "PLATFORM_USER",
    f"{p}/platform/token":         "PLATFORM_TOKEN",
    f"{p}/platform/base":          "PLATFORM_BASE",
    f"{p}/anthropic/api-key":      "ANTHROPIC_API_KEY",
}
OPTIONAL = {
    # PREFERRED over the metered key above; entrypoint.sh probes it and falls
    # back on its own, so an absent — or expired-and-not-yet-renewed — value
    # degrades BILLING instead of breaking the run.
    f"{p}/anthropic/oauth-token":  "CLAUDE_CODE_OAUTH_TOKEN",
    # Lets the agent push a branch instead of pasting a diff into a ticket.
    # Only for installs without their own GitHub App; see the block below.
    f"{p}/github/token":           "GITHUB_TOKEN",
}
# The GitHub App made for this client alone (ops/agent/github_app.py). The private key stays
# in this process: only the one-hour token made from it reaches the environment.
APP = [f"{p}/github/app-id", f"{p}/github/app-private-key"]
names = list(REQUIRED)
found = {x["Name"]: x["Value"] for x in
         ssm.get_parameters(Names=names, WithDecryption=True)["Parameters"]}
missing = [n for n in names if n not in found]
if missing:
    print(f"# missing required: {missing}", file=sys.stderr)
    sys.exit(1)
# Fetched SEPARATELY so one absent optional name cannot fail the required batch.
try:
    for x in ssm.get_parameters(Names=list(OPTIONAL), WithDecryption=True)["Parameters"]:
        found[x["Name"]] = x["Value"]
except Exception:
    pass
repo = os.environ["AGENT_GITHUB_REPO"]
# Missing names come back in InvalidParameters, not as an exception. An exception
# means the store could not be read, not that the app is absent.
app_unreadable = False
try:
    got = {x["Name"]: x["Value"] for x in
           ssm.get_parameters(Names=APP, WithDecryption=True)["Parameters"]}
except Exception as e:
    got = {}
    app_unreadable = True
    print(f"::warning:: could not read the GitHub login: {e}", file=sys.stderr)
app = {k: got[k] for k in APP if k in got}
if app or app_unreadable:
    # Drop the shared token whenever this client has its own login, whenever the
    # repository is blank (PRs disabled), and whenever the login could not be
    # read. Falling back to the shared token would undo a refusal, and a store
    # error must not hand this run a credential that can reach other clients.
    found.pop(f"{p}/github/token", None)
    if app and repo:
        try:
            import code_pr, github_app
            # This repository (the wiki) and the submodules in code-repos.json: those, and nothing else.
            found[f"{p}/github/token"] = github_app.token(app[APP[0]], app[APP[1]], code_pr.client_repos(repo))
            print(f"export GITHUB_TOKEN_PROVED_FOR='{repo}'")
        except Exception as e:
            print(f"::warning:: no GitHub access this run: {e}", file=sys.stderr)
for name, var in list(REQUIRED.items()) + list(OPTIONAL.items()):
    if name in found:
        v = found[name].replace("'", "'\"'\"'")
        print(f"export {var}='{v}'")
PY
)" || { say "::error:: secret fetch failed"; result error "" "secret fetch failed"; exit 1; }
eval "$CREDS"; unset CREDS
# Every ticket-system call goes through the tracker contract (ops/tracker/).
tracker () { "$ROOT/ops/tracker/tracker" "$@"; }
# The bot is whoever these credentials authenticate as. Matched by accountId,
# never display name: anyone can rename themselves "IP Bot" and a comment from
# them would then count as ours (sweeps skip it, the retry guard miscounts).
BOT_ACCOUNT_ID="$(tracker whoami 2>/dev/null)"
export BOT_ACCOUNT_ID
[ -n "$BOT_ACCOUNT_ID" ] || { say "::error:: tracker whoami returned no account id — credentials not working"; result error "" "cannot resolve the bot account"; exit 1; }

# ── Shell tier (optional) ─────────────────────────────────────────────────────
# Without a key this runs REST-only and the skill's preflight degrades on its
# own. Deliberately OPTIONAL rather than required, so adding the secret turns
# the tier on with NO redeploy — and a key removed or rotated badly degrades the
# agent instead of breaking it. The baked ssh config already points at this
# exact path.
SSH_KEY=/tmp/.ssh/agent_key
if [ -n "${SHELL_TIER_HOST:-}" ] && [ ! -s "$SSH_KEY" ]; then
  mkdir -p /tmp/.ssh && chmod 700 /tmp/.ssh
  if SECRET_PREFIX="$SECRET_PREFIX" python3 - > "$SSH_KEY.tmp" 2>/dev/null <<'PY'
import boto3, os, sys
ssm = boto3.client("ssm", region_name=os.environ.get("AWS_REGION", "us-west-2"))
try:
    v = ssm.get_parameter(Name=os.environ["SECRET_PREFIX"].rstrip("/") + "/shell/private-key",
                          WithDecryption=True)["Parameter"]["Value"]
except Exception:
    sys.exit(1)
# The store round-trips fine, but a key pasted without its trailing newline
# makes OpenSSH reject the whole file as malformed. Normalise rather than trust.
sys.stdout.write(v if v.endswith("\n") else v + "\n")
PY
  then
    mv "$SSH_KEY.tmp" "$SSH_KEY" && chmod 600 "$SSH_KEY"
    say "shell tier enabled (key from the secret store)"
  else
    rm -f "$SSH_KEY.tmp"
    say "no shell key in the store — running REST-only (the purge will escalate)"
  fi
fi

# ── Budget helper ─────────────────────────────────────────────────────────────
# Derived from the platform's own deadline so it tracks the configured timeout.
# The reserve is what pays for the recovery path — without it a timeout kills
# the agent mid-flight AND leaves no time to put the ticket back.
#
# All three marks are exported as ABSOLUTE EPOCHS. Durations alone could not be
# acted on: the agent was told "75% of 824s" with no idea when the 824s began.
export_budget () {
  local now_ms=$(( $(date +%s) * 1000 ))
  BUDGET=$(( (${AGENT_DEADLINE_MS:-0} - now_ms) / 1000 - BUDGET_RESERVE_S ))
  [ "$BUDGET" -lt 60 ] && BUDGET=60
  local start; start="$(date +%s)"
  local soft=$(( BUDGET * SOFT_DEADLINE_PCT / 100 ))
  local wrap=$(( BUDGET - WRAPUP_RESERVE_S ))
  [ "$wrap" -gt "$soft" ] || wrap="$soft"
  export AGENT_BUDGET_S="$BUDGET"
  export AGENT_DEADLINE_EPOCH=$(( start + BUDGET ))
  export AGENT_SOFT_DEADLINE_EPOCH=$(( start + soft ))
  export AGENT_WRAPUP_EPOCH=$(( start + wrap ))
  export AGENT_PARTIAL_FILE=/tmp/agent-partial
  rm -f "$AGENT_PARTIAL_FILE"
}

# ── Self-test ─────────────────────────────────────────────────────────────────
# Runs the preflight and NOTHING else. The only way to prove the shell tier
# works FROM HERE — a key fetched from the store says nothing about whether the
# sandbox's egress reaches the host — and it stays useful afterwards as a health
# check that can be run any time without touching the queue.
if [ "$(printf '%s' "$EVENT" | jq -r '.selftest // empty' 2>/dev/null)" = "true" ]; then
  say "preflight self-test"
  R_REST="$("$ROOT/ops/platform/api.sh" GET "${PLATFORM_PROBE_PATH}" 2>&1 | tail -1)"
  # api.sh always ends its output with "HTTP <code>". NOTHING AT ALL means OUR
  # OWN script died before it reached the network — a defect in THIS image, not
  # an outage — so report `error`, which makes CI roll the deploy back. A helper
  # bug once made every script exit silently, this probe read empty, and the old
  # verdict logic still said `ok`.
  if ! grep -q '^HTTP [0-9]' <<<"$R_REST"; then
    say "::error:: REST probe produced no HTTP status — the helper died before the network (image defect)"
    result error selftest "rest=<no output: helper crashed> — the image cannot reach the platform"
    exit 0
  fi
  R_JIRA="$(tracker whoami >/dev/null 2>&1 && echo ok || echo FAILED)"

  # ⚠️ HTTP 200 IS NOT PROOF THE QUERY CAN SEE ANYTHING. An unauthorized or
  # mis-scoped Jira search returns 200 with an empty `issues` list, which is
  # indistinguishable from a genuinely idle queue — that is how a sweep reported
  # "(none)" while two tickets sat stale, one at 219 days. So assert a NON-ZERO
  # count against a query that must never be empty.
  R_COUNT="$(tracker count 2>/dev/null)"
  case "$R_COUNT" in ''|*[!0-9]*) R_COUNT=0 ;; esac
  if [ "$R_COUNT" -lt 1 ]; then
    say "::error:: Jira answered but returned ZERO issues for an unfiltered project query"
    say "::error:: credentials are reaching Jira without SEEING the project — do NOT trust any sweep"
    result degraded selftest "rest=$R_REST jira=$R_JIRA jira-visibility=BLIND"
    exit 0
  fi

  R_SSH=skipped
  if [ -n "${SHELL_TIER_HOST:-}" ]; then
    R_SSH="$(timeout 60 ssh -o BatchMode=yes -o ConnectTimeout=20 "$SHELL_TIER_HOST" 'echo SSH_OK' 2>&1 | tail -1)"
  fi

  # The MODEL credential, via the REAL selection code in entrypoint.sh — claims
  # nothing, writes nothing. Capture ONCE, then surface EVERYTHING; do not pipe
  # straight into a grep. `… | grep '^auth:'` silently discarded every other
  # line entrypoint.sh prints, and that hid three separate things in one day:
  # the push probe's verdict, the token-expiry countdown, and the warning that
  # fires when expiry is near. The self-test is the natural health check, so a
  # warning that only ever appears here is a warning nobody receives.
  E_OUT="$(AGENT_AUTH_ONLY=1 /usr/local/bin/entrypoint.sh 2>&1)"
  R_AUTH="$(printf '%s\n' "$E_OUT" | grep '^auth:' | tail -1)"
  grep -v '^auth:' <<<"$E_OUT" | while IFS= read -r l; do
    [ -n "$l" ] && say "  entrypoint: $l"
  done
  say "rest=$R_REST jira=$R_JIRA ssh=$R_SSH ${R_AUTH:-auth:UNKNOWN}"

  if [ "$R_REST" != "HTTP 200" ]; then
    # A real non-200 is the SITE's problem, not the image's: degraded, keep.
    result degraded selftest "rest=$R_REST (the platform answered, but not 200) jira=$R_JIRA ssh=$R_SSH ${R_AUTH:-auth:UNKNOWN}"
  elif [ -z "${SHELL_TIER_HOST:-}" ] || [ "$R_SSH" = "SSH_OK" ]; then
    result ok selftest "rest=$R_REST jira=$R_JIRA shell=$R_SSH ${R_AUTH:-auth:UNKNOWN}"
  else
    result degraded selftest "rest=$R_REST jira=$R_JIRA shell-tier=FAILED ($R_SSH) ${R_AUTH:-auth:UNKNOWN}"
  fi
  exit 0
fi

# ── Positive control, on EVERY real run ───────────────────────────────────────
# LOAD-BEARING: this used to run only in the self-test above, and on real runs
# was a step the skill TOLD the agent to take. So a blind sweep exited 0 and was
# labelled `ok`, and a blind tick reported "queue empty": the exact incident
# this repo exists for, reproduced by its own runner. Now the runner checks
# before it sweeps, picks or starts the agent, and a blind run is `degraded`.
degraded_unrun () {  # degraded_unrun <verb> <rc> [mode]
  local why
  [ "$2" -eq 3 ] && why="tracker-visibility=BLIND (zero tickets visible)" || why="tracker $1 failed (exit $2)"
  say "::error:: $why. Nothing swept, nothing claimed, the agent was not started."
  result degraded "${3:-}" "$why; treat this run as UNRUN, not as an empty queue"
  exit 0
}
tracker count >/dev/null 2>&1; RC_SIGHT=$?
if [ "$RC_SIGHT" -ne 0 ]; then
  MODE="$(printf '%s' "$EVENT" | jq -r 'if .sweep == true then "sweep" else (.ticket // "") end' 2>/dev/null)"
  degraded_unrun count "$RC_SIGHT" "$MODE"
fi

# ── Sweep mode ────────────────────────────────────────────────────────────────
# {"sweep":true} runs the skill with NO ticket argument — the queue-wide pass.
#
# ⚠️ WITHOUT THIS THE SWEEPS NEVER RUN. Every other path here resolves a
# concrete ticket and calls the skill in single-ticket mode, which skips the
# sweeps by design. So the reply sweep, the stale-holding sweep, the merge-ready
# report and the readiness check were DEAD CODE for the unattended agent from
# the day they were written — and every run said so in its own report for weeks
# before anyone wired it up.
#
# Schedule it SEPARATELY and LESS OFTEN than the ticket tick: the sweeps are
# read-mostly, they re-cover the same ground, and most of what they catch moves
# on the order of days. Daily is enough.
if [ "$(printf '%s' "$EVENT" | jq -r '.sweep // empty' 2>/dev/null)" = "true" ]; then
  say "sweep mode — queue-wide pass"
  export_budget
  say "running the sweep with a ${BUDGET}s budget"
  set +e
  timeout --signal=TERM --kill-after=20 "$BUDGET" /usr/local/bin/entrypoint.sh ""
  RC=$?
  set -e
  say "usage: $(usage_json)"
  if [ "$RC" -eq 0 ]; then
    result ok sweep "queue-wide sweeps completed"
  elif [ "$RC" -eq 124 ] || [ "$RC" -eq 137 ]; then
    # A sweep claims nothing, so a timeout here strands no ticket — the pass was
    # just cut short. Safe to report and let the next one retry.
    say "::error:: sweep exceeded the ${BUDGET}s budget"
    result timeout sweep "exceeded ${BUDGET}s; no ticket claimed, safe to retry"
  else
    result error sweep "exit $RC"
  fi
  exit 0
fi

# ── Pick the ticket ───────────────────────────────────────────────────────────
TICKET="$(printf '%s' "$EVENT" | jq -r '.ticket // empty' 2>/dev/null)"

if [ -n "$TICKET" ]; then
  [[ $TICKET =~ ^${DESK_PROJECT}-[0-9]{1,19}$ ]] \
    || { result error "$TICKET" "bad ticket key"; exit 0; }
else
  # CLAIMABLE = the ball is with us and no run owns it. See
  # docs/ATLASSIAN.md §Queue status semantics for why each status is in or out.
  # ⚠️ Omitting the handed-back status is INVISIBLE: the run reports "queue
  # empty" and exits 0, which looks identical to a genuinely idle queue.
  CLAIMABLE="$(CLAIMABLE_STATUSES="$CLAIMABLE_STATUSES" tracker claimable)"; RC_CLAIM=$?
  [ "$RC_CLAIM" -eq 0 ] || degraded_unrun claimable "$RC_CLAIM"
  TICKET="${CLAIMABLE%%$'\n'*}"

  # ── Fallback: a reply we have not answered ──────────────────────────────────
  # Status alone cannot see a CONVERSATION. A comment changes no status, so a
  # client answering a question, or a human saying "publish it", lands on a
  # ticket that is holding/closed and fires nothing. On one desk a client
  # confirmed a same-day event and a human commented "Publish it." — both
  # unheard, and the work had to be done by hand.
  #
  # Wake rule: the bot has commented before (so this is OUR work being replied
  # to) AND the newest comment is by someone else. Deliberately ignores
  # assignee: a ticket escalated TO a human, which they then comment on, is them
  # handing it back.
  #
  # ⚠️ DONE TICKETS COUNT. Filtering `statusCategory != Done` silently excludes
  # the most common case of all — desks close tickets themselves and clients
  # reply to the CLOSURE EMAIL. Bounded to 14 days so the scan stays cheap.
  #
  # In-progress IS included, but only when STALE: a ticket updated inside the
  # ceiling may belong to a run still working it, and re-claiming would
  # double-post a client-visible comment.
  if [ -z "$TICKET" ]; then
    say "nothing claimable by status — checking for unanswered replies"
    RECENT="$(tracker recent 14)"; RC_RECENT=$?
    [ "$RC_RECENT" -eq 0 ] || degraded_unrun recent "$RC_RECENT"
    NOW_EPOCH="$(date +%s)"
    TICKET="$(while IFS=$'\t' read -r k st upd; do
          [ -z "$k" ] && continue
          if [ "$st" = "In progress" ]; then
            U="$(date -d "$upd" +%s 2>/dev/null || echo 0)"
            # 1200s > the 900s ceiling, so anything older cannot still be running.
            [ "$U" -gt 0 ] && [ $(( NOW_EPOCH - U )) -lt 1200 ] && continue
          fi
          AUTHORS="$(tracker comments "$k" | jq -r '.[].author' 2>/dev/null)"
          [ -z "$AUTHORS" ] && continue
          grep -qxF "$BOT_ACCOUNT_ID" <<<"$AUTHORS" || continue       # not our work
          [ "$(printf '%s\n' "$AUTHORS" | tail -1)" = "$BOT_ACCOUNT_ID" ] && continue  # we spoke last
          echo "$k"; break
        done <<<"$RECENT")"
    if [ -n "$TICKET" ]; then
      ST="$(tracker status "$TICKET" 2>/dev/null || echo '?')"
      say "resuming $TICKET ($ST) — it has a reply we have not answered"
      export AGENT_RESUME=1
      # A reply on a CLOSED ticket usually needs an answer and possibly a small
      # follow-up, not a reopen-and-redo. The skill decides; this just tells it
      # which situation it is in so it does not restart the ticket.
      case "$ST" in Done|Closed|Canceled) export AGENT_REPLY_ON_CLOSED=1 ;; esac
    fi
  fi

  if [ -z "$TICKET" ]; then
    say "queue empty"
    result empty "" "nothing claimable, and no unanswered replies in the last 14d"
    exit 0
  fi
fi
say "selected $TICKET"

# ── Retry guard ───────────────────────────────────────────────────────────────
# One ticket was retried three times in 30 minutes, each run hitting the ceiling
# having written NOTHING — the same cold start, the same plan, the same death. A
# third identical attempt learns nothing the first two did not.
#
# REASSIGNING is what makes this safe to repeat: the picker only claims tickets
# assigned to the bot, so once a human owns it no tick selects it again, even if
# an escalated transition is not legal from this request type's current status.
if [ "$(printf '%s' "$EVENT" | jq -r '.force // empty' 2>/dev/null)" != "true" ]; then
  STOPS="$(tracker comments "$TICKET" \
    | python3 "$ROOT/ops/agent/retry-guard.py" "$RETRY_WINDOW_H" 2>/dev/null || echo 0)"
  case "$STOPS" in ''|*[!0-9]*) STOPS=0 ;; esac
  if [ "$STOPS" -ge "$RETRY_MAX" ]; then
    say "::error:: $TICKET already stopped $STOPS times in ${RETRY_WINDOW_H}h — not retrying the same plan; escalating to a human"
    [ -n "${ESCALATE_ACCOUNT_ID:-}" ] && { tracker assign "$TICKET" "$ESCALATE_ACCOUNT_ID" >/dev/null || true; }
    tracker transition "$TICKET" Escalated >/dev/null 2>&1 \
      || say "Escalated is not a legal move from here; reassigned only (still unclaimable)"
    tracker comment "$TICKET" internal <<<\
      "Retry guard: the automated runner has stopped on this ticket $STOPS times in the last ${RETRY_WINDOW_H}h without finishing, so it will not try the same thing again. Assigned to a human. The progress notes above list what is already live. Likely next step: split the ticket, or run it interactively. To let the runner try again anyway, invoke it with {\"ticket\":\"$TICKET\",\"force\":true}." >/dev/null 2>&1 || true
    result escalated "$TICKET" "retry guard: $STOPS automated stops in ${RETRY_WINDOW_H}h; assigned to a human"
    exit 0
  fi
fi

# ── Money and outages are decided by code, not by the model ──────────────────
# triage.py's never_autonomous routes (money, outages) used to be advice the
# skill passed to the agent. Advice can be talked out of by a ticket that says
# "this is pre-approved". So the runner routes the ticket itself and never
# launches the agent on one of those: it hands it to a human and stops.
TRIAGE="$("$ROOT/ops/queue/triage.py" "$TICKET" 2>/dev/null)" \
  || { say "::error:: triage could not read $TICKET — not launching blind"; result error "$TICKET" "triage failed"; exit 0; }
if [ "$(jq -r '.never_autonomous' <<<"$TRIAGE")" = "true" ]; then
  RULE="$(jq -r '.rule' <<<"$TRIAGE")"
  say "$TICKET routes to a human ($RULE) — the agent is not launched"
  [ -n "${ESCALATE_ACCOUNT_ID:-}" ] && { tracker assign "$TICKET" "$ESCALATE_ACCOUNT_ID" >/dev/null || true; }
  tracker transition "$TICKET" Escalated >/dev/null 2>&1 || true
  tracker comment "$TICKET" internal <<<\
    "Routed to a person before any automated work: this ticket matches the '$RULE' rule, which the runner never hands to the agent. $(jq -r '.why' <<<"$TRIAGE")" >/dev/null 2>&1 || true
  result escalated "$TICKET" "never_autonomous ($RULE); agent not launched"
  exit 0
fi

# ── Run ───────────────────────────────────────────────────────────────────────
export_budget
say "running /ticket-queue $TICKET with a ${BUDGET}s budget"
set +e
timeout --signal=TERM --kill-after=20 "$BUDGET" /usr/local/bin/entrypoint.sh "$TICKET"
RC=$?
set -e

# One greppable line per run, killed or not. The result JSON carries the same
# numbers; this one is for a human scrolling the log.
say "usage: $(usage_json)"

# ── Outcome ───────────────────────────────────────────────────────────────────
# The verdict on a clean exit lives in ops/agent/outcome.sh; the demo runs it too.
if [ "$RC" -eq 0 ]; then
  # shellcheck source=ops/agent/outcome.sh
  . "$ROOT/ops/agent/outcome.sh"
  outcome_after_clean_exit
  exit 0
fi

# EVERY non-zero exit takes the same rescue path. The skill claims a ticket
# BEFORE doing any work, so ANY death after that point strands it in-progress
# forever — invisible to the next tick, which only picks up claimable statuses.
# This used to be timeout-only; an auth or rate-limit failure (a real
# possibility, since a shared subscription limit can be spent mid-run) fell
# through to a bare error and stranded the ticket.
if [ "$RC" -eq 124 ] || [ "$RC" -eq 137 ]; then
  WHY="exceeded the ${BUDGET}s budget"; STATUS="timeout"
else
  WHY="agent exited $RC"; STATUS=error
fi
say "::error:: $TICKET $WHY"

# The note carries the agent's PROGRESS LOG. The generic note used to say only
# "any writes already applied are live", so every resume trusted nothing and
# re-checked everything: two runs each spent ~7 minutes confirming work the
# killed run had already finished. A line per completed write, posted here, is
# what lets the next run trust it and skip the checks.
PROGRESS=""
if [ -s "${AGENT_PROGRESS_FILE:-}" ]; then
  # HEAD AND TAIL, not just tail: the first lines name the plan, the last name
  # where it died. Bounded so a runaway log cannot become a 30KB comment.
  if [ "$(wc -l < "$AGENT_PROGRESS_FILE")" -gt 40 ]; then
    PROGRESS="$(head -15 "$AGENT_PROGRESS_FILE"; echo '…'; tail -25 "$AGENT_PROGRESS_FILE")"
  else
    PROGRESS="$(cat "$AGENT_PROGRESS_FILE")"
  fi
  PROGRESS="$(printf '%s' "$PROGRESS" | head -c 4000)"
fi
stop_note () {  # stop_note <what happened to the ticket>
  if [ -n "$PROGRESS" ]; then
    printf 'Automated run stopped (%s). %s\n\nPROGRESS LOG from the stopped run (one line per completed step; these are live, do not redo them — spot-check one and continue from the last line):\n%s\n' "$WHY" "$1" "$PROGRESS"
  else
    printf 'Automated run stopped (%s). %s The stopped run recorded no completed writes in its progress log.\n' "$WHY" "$1"
  fi
}

# Check where the ticket ACTUALLY is before trying to rescue it. A run killed
# during analysis — before anything was claimed — leaves the ticket claimable,
# where "no transition available" is the correct and HEALTHY answer, not
# evidence of stranding. Reporting that as "may be stranded" sends someone
# hunting for a problem that does not exist, which is exactly what happened.
CUR="$(tracker status "$TICKET" 2>/dev/null || echo '?')"
if grep -qiF ",$CUR," <<<",$CLAIMABLE_STATUSES,"; then
  if [ -n "$PROGRESS" ]; then
    # Not claimed, yet it logged steps: still worth the note, or the next run
    # repeats them blind.
    tracker comment "$TICKET" internal <<<\
      "$(stop_note "The ticket is still $CUR and will be retried on the next pass.")" >/dev/null 2>&1 || true
    say "$TICKET is still $CUR — progress log posted for the next run"
    result "$STATUS" "$TICKET" "$WHY; still $CUR; progress log posted"
    exit 0
  fi
  say "$TICKET is still $CUR — never claimed, nothing to roll back; the next run picks it up"
  result "$STATUS" "$TICKET" "$WHY before claiming; still $CUR, no changes"
  exit 0
fi

BACK="${CLAIMABLE_STATUSES%%,*}"
say "$TICKET is in '$CUR' — returning it to $BACK"
if tracker transition "$TICKET" "$BACK" >/dev/null 2>&1; then
  # INTERNAL, not public: this is an infrastructure stumble, not client news.
  tracker comment "$TICKET" internal <<<\
    "$(stop_note "The ticket has been returned to $BACK and will be retried on the next pass. Nothing was rolled back.")" >/dev/null 2>&1 || true
  say "$TICKET returned to $BACK"
  result "$STATUS" "$TICKET" "$WHY; returned to $BACK"
else
  say "::error:: $TICKET is in '$CUR' with no legal move back to $BACK — STRANDED, needs a human"
  result "$STATUS" "$TICKET" "$WHY; stranded in '$CUR', could not return to $BACK"
fi
exit 0
