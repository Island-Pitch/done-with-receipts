#!/usr/bin/env bash
# In-container entrypoint. Freshness -> writable checkout -> push probe ->
# credential preflight -> `claude -p "/ticket-queue [KEY]"`.
#
# Arg 1 is an optional issue key; blank means "drain the queue" (the skill's own
# default). This file contains NO judgement about the work — that is the skill's
# job, and both runners must get the same copy of it.
set -euo pipefail

TICKET="${1:-}"
ROOT="${AGENT_REPO_ROOT:-/repo}"
[ -f "$ROOT/ops/agent/config.sh" ] && . "$ROOT/ops/agent/config.sh"
KEY_RE="^(${DESK_PROJECT:-DESK})-[0-9]{1,19}$"

if [ -n "$TICKET" ] && ! [[ $TICKET =~ $KEY_RE ]]; then
  echo "::error:: rejected ticket key: $TICKET" >&2
  exit 2
fi

echo "=== $(date -u +%FT%TZ) ${AGENT_NAME:-ticket-agent} starting ${TICKET:-(full queue)} ==="

# ── Freshness ─────────────────────────────────────────────────────────────────
# The image carries tools; the repo carries the flow. Without this pull the
# container silently runs whatever skill it started life with — the exact
# interactive-vs-unattended drift the skill header warns about. A FAILED PULL IS
# A HARD STOP, not a warning.
#
# AGENT_SKIP_PULL=1 is for the serverless target, where the repo is BAKED into
# the image and there is no .git to pull from. There the equivalent guarantee is
# the stamped source commit, logged below.
if [ "${AGENT_SKIP_PULL:-0}" = "1" ]; then
  echo "repo baked at ${AGENT_REPO_SHA:-unknown} (pull skipped)"
else
  git config --global --add safe.directory "$ROOT"
  git -C "$ROOT" pull --ff-only --quiet || {
    echo "::error:: git pull failed — refusing to run on a possibly stale skill" >&2
    exit 3
  }
  echo "repo at $(git -C "$ROOT" rev-parse --short HEAD) on $(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
fi

# ── The agent's working copy: rebuilt from $ROOT on EVERY invocation ──────────
# Two trees, on purpose. $ROOT holds the tools the agent RUNS (bin/, ops/,
# scripts/hooks/); on the serverless target it is the read-only image. The agent
# WORKS in /tmp/repo, and may write only its wiki/ and the code it checks out in
# /tmp/code to propose a fix (claude-settings.json, and
# guard-secrets.py via AGENT_WRITE_ROOT). So nothing the agent writes is ever
# executed. See SECURITY.md.
#
# Rebuilt every time, never cached: /tmp survives between warm invocations, so
# a cached copy would carry one run's leftovers (or one prompt-injected run's
# plants) into the next. Removed from the copy: .git (a credential or a hook
# can live there), .env (the credential itself), and the INTERACTIVE settings,
# which Claude Code would otherwise merge into this run's: their allow list and
# their PATH hook are for a person at the keyboard. The skill stays.
rm -rf /tmp/repo /tmp/code /tmp/agent-code-git && mkdir -p /tmp/repo
cp -a "$ROOT/." /tmp/repo/
rm -rf /tmp/repo/.git /tmp/repo/.env /tmp/repo/.claude/settings.json /tmp/repo/.claude/settings.local.json
cd /tmp/repo
git config --global --add safe.directory /tmp/repo
git config --global user.email "${GIT_AUTHOR_EMAIL:-bot@example.com}"
git config --global user.name  "${BOT_DISPLAY_NAME:-IP Bot}"
git init --quiet
git checkout -q -b "agent/${TICKET:-sweep}-$(date -u +%Y%m%d-%H%M%S)"
git add -A >/dev/null 2>&1
git commit -q -m "baseline ${AGENT_REPO_SHA:-unknown}" >/dev/null 2>&1 || true
cd - >/dev/null

# ── Capability probe: every invocation ─────────────────────────────────────
# A warm container once skipped this because it sat behind a setup guard, so
# most production runs believed they could not push. Capability is
# re-established every time, like the working copy above.
cd /tmp/repo
# AGENT_CAN_PUSH is derived from a PERMISSION PROBE, never from the token
# being non-empty — `[ -n "$GITHUB_TOKEN" ]` is equally true for a read-only
# token, so presence-as-capability makes the container announce "push
# available", lets the agent do the work, 403 at the push, and report a run
# that looks like every other one. Authentication proves WHO; only
# permissions.push proves WHAT.
#
# Fails CLOSED: an unreachable API, a mangled body, a revoked token and an
# under-scoped token all land on 0, which is a supported, tested path (the
# agent commits locally and reports the diff). A false 0 costs one note; a
# false 1 costs work the agent believes it saved.
GH_REPO="${AGENT_GITHUB_REPO:-}"
export AGENT_CAN_PUSH=0
if [ -n "${GITHUB_TOKEN:-}" ] && [ -n "$GH_REPO" ]; then
  if [ "${GITHUB_TOKEN_PROVED_FOR:-}" = "$GH_REPO" ]; then
    # github_app.py made this token minutes ago and checked it can write here
    # and reach nothing else. It lives an hour, so the expiry warning is noise.
    PUSH_OK=true
  else
  # 10s total: this runs on every cold start and must never hang the budget.
  # -D captures the headers, because the same call that proves write access
  # also carries the token's expiry — one round trip, both facts.
  PUSH_OK="$(curl -s --max-time 10 -D /tmp/gh-probe-headers \
               -H "Authorization: Bearer ${GITHUB_TOKEN}" \
               -H 'Accept: application/vnd.github+json' \
               "https://api.github.com/repos/${GH_REPO}" \
             | jq -r '.permissions.push // false' 2>/dev/null || echo false)"

  # A fine-grained token expires — 366 days is the ceiling — and expiry is
  # SILENT: the token simply stops authenticating, the probe returns false,
  # and the agent degrades to pasting patches into tickets forever without
  # anyone being told why. GitHub reports the date on every authenticated
  # response, so the warning costs nothing extra and cannot drift out of
  # date the way an external calendar reminder would.
  GH_EXP="$(grep -i '^github-authentication-token-expiration:' /tmp/gh-probe-headers 2>/dev/null \
            | cut -d' ' -f2- | tr -d '\r' || true)"
  if [ -n "${GH_EXP:-}" ]; then
    GH_EXP_S="$(date -d "$GH_EXP" +%s 2>/dev/null || echo 0)"
    if [ "$GH_EXP_S" -gt 0 ]; then
      GH_EXP_DAYS=$(( (GH_EXP_S - $(date +%s)) / 86400 ))
      echo "  GITHUB_TOKEN expires in ${GH_EXP_DAYS}d (${GH_EXP})"
      [ "$GH_EXP_DAYS" -le 30 ] && \
        echo "::warning:: GITHUB_TOKEN expires in ${GH_EXP_DAYS} days (${GH_EXP}) — rotate it" >&2
    fi
  fi
  rm -f /tmp/gh-probe-headers
  fi
  if [ "$PUSH_OK" = "true" ]; then
    # The token never lands in .git/config, where the agent's Read tool
    # could see it. The helper reads it from the environment at push time.
    git remote remove origin 2>/dev/null || true
    git remote add origin "https://github.com/${GH_REPO}.git"
    git config credential.https://github.com.helper \
      '!f() { echo username=x-access-token; echo "password=$GITHUB_TOKEN"; }; f'
    # PUSH IS NOT PR. The "baseline" commit above has no parent, so a branch
    # built on it shares no history with the default branch and GitHub 422s
    # every PR from it ("no history in common") — AFTER the push has already
    # succeeded. By the time that was found, ~15 orphan branches had
    # stranded their knowledge. Re-root every run, not only cold: a warm
    # container still holds the LAST ticket's branch.
    BR="${DEFAULT_BRANCH:-main}"
    if git fetch -q --depth=1 origin "$BR" 2>/dev/null \
       && git checkout -q -f -B "agent/${TICKET:-sweep}-$(date -u +%Y%m%d-%H%M%S)" FETCH_HEAD \
       && git clean -fdq; then
      export AGENT_CAN_PUSH=1
      echo "  git push available (probed: write on ${GH_REPO}); branch $(git rev-parse --abbrev-ref HEAD) on origin/$BR $(git rev-parse --short HEAD)"
    else
      echo "::warning:: push probed OK but fetching origin/$BR failed — no PR possible, so AGENT_CAN_PUSH=0" >&2
    fi
  else
    echo "::warning:: GITHUB_TOKEN present but CANNOT push to ${GH_REPO}" >&2
    echo "  (expired, revoked, or Contents not Read/Write)"
    echo "  knowledge edits will be committed locally and reported on the ticket instead"
  fi
else
  echo "  no GITHUB_TOKEN — knowledge edits can be committed locally but NOT pushed;"
  echo "  report the diff on the ticket instead"
fi
# Mirror of the auth file below: the probe's verdict must reach the
# invocation RESULT, not just stdout — a capability nobody reports is one
# nobody can act on.
printf '%s' "$AGENT_CAN_PUSH" > /tmp/agent-can-push 2>/dev/null || true
cd - >/dev/null
export AGENT_REPO_DIR=/tmp/repo

# ── Credentials ───────────────────────────────────────────────────────────────
# On a container target these come from a bind-mounted read-only .env; on the
# serverless target the caller has already exported them from the secret store.
# Source the file when it exists, then require the CREDENTIALS themselves rather
# than the file — that is what both targets actually depend on.
if [ -f "$ROOT/.env" ]; then
  set -a; . "$ROOT/.env"; set +a
fi
# Whatever the tracker is, it has to answer. Checked through the contract, so
# this line does not change when the adapter does.
"$ROOT/ops/tracker/tracker" whoami >/dev/null || {
  echo "::error:: the tracker did not answer whoami — mount .env or export its credentials" >&2
  exit 1
}

# ── Auth: subscription first, metered key as the fallback ─────────────────────
# Both may be PRESENT, but they must not both be EXPORTED: a set
# ANTHROPIC_API_KEY wins, so "adding" the subscription token without removing
# the key keeps billing metered while looking exactly like a successful switch.
# Pick one here, deliberately, and log which.
#
# This is a PREFLIGHT, NOT A RETRY. A subscription failure mid-run cannot be
# retried on the key: the skill claims the ticket and posts client-visible
# comments, so a second pass could DOUBLE-POST — the worst failure mode in this
# system. Before the agent starts is the only safe place to choose. Costs one
# trivial model call.
MODEL="${MODEL:-claude-opus-5}"
AUTH=
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
  if env -u ANTHROPIC_API_KEY timeout 60 \
       claude -p 'reply with the single word: ok' --model "$MODEL" >/dev/null 2>&1; then
    unset ANTHROPIC_API_KEY
    AUTH=subscription
  else
    # An expired token and a spent subscription limit look identical from here,
    # and both mean the same thing: use the other credential.
    echo "::warning:: subscription-fallback — token failed preflight (expired or rate-limited); running on the metered API key" >&2
    unset CLAUDE_CODE_OAUTH_TOKEN
  fi
fi
if [ -z "$AUTH" ]; then
  : "${ANTHROPIC_API_KEY:?no usable Claude credential — set CLAUDE_CODE_OAUTH_TOKEN (claude setup-token) or ANTHROPIC_API_KEY}"
  AUTH=metered-api-key
fi
echo "auth: $AUTH"
# Which credential paid is otherwise invisible: the platform's report line
# carries duration and memory, never tokens or billing. The runner reads this
# back into the invocation result, so a fallback that has quietly become
# permanent shows up instead of just costing money.
echo "$AUTH" > /tmp/agent-auth 2>/dev/null || true

# AGENT_AUTH_ONLY=1 stops here: the credential has been chosen, probed and
# reported, and NO ticket has been touched. The self-test uses this to prove the
# model credential from inside the runtime — without it, the first proof that
# the subscription token works would be a real ticket.
#
# An `if` block, not `[ … ] && exit 0`: under `set -e` a false test on the left
# of && takes the whole list non-zero and kills the script.
if [ "${AGENT_AUTH_ONLY:-0}" = "1" ]; then
  exit 0
fi

# ── Run ───────────────────────────────────────────────────────────────────────
# Default permission mode, NOT acceptEdits: acceptEdits approves any edit in the
# working directory, which outranks a narrow allow list. Under -p a call that
# is not allowed is refused, because nobody is there to answer the prompt. The
# allow list in claude-settings.json is the whole of what the agent can do.
#
# --tools: the CLI ships others (Monitor runs shell commands and the guard hook
# never sees them), so only the ones the agent needs exist in this run.
#
# stream-json, not the default text output: text mode printed nothing until the
# agent finished, so a run killed at the ceiling left an empty log, and no mode
# recorded tokens. See ops/agent/stream-log.py.
#
# NOT `exec`, because there is a pipe. The exit code that matters is the AGENT's,
# never the logger's: PIPESTATUS[0]. timeout(1) still reaches the agent, because
# it signals the whole process group, not just this shell.
export AGENT_USAGE_FILE="${AGENT_USAGE_FILE:-/tmp/agent-usage.json}"
# The agent's tools resolve from $ROOT/bin, first on a PATH with no relative
# entries, so no file in the working copy can shadow one. ENV_FILE=/dev/null:
# credentials are already exported, and a .env planted in the working copy must
# never be sourced. The agent cannot change any of these: no VAR= prefixes, no
# export (guard-secrets.py).
export AGENT_TOOLS="$ROOT" AGENT_WRITE_ROOT=/tmp/repo/wiki:/tmp/code ENV_FILE=/dev/null TICKET
PATH="$ROOT/bin:$(printf '%s' "$PATH" | tr ':' '\n' | grep '^/' | paste -sd: -)"
export PATH
STREAM_LOG="${AGENT_STREAM_LOG:-$ROOT/ops/agent/stream-log.py}"
cd "${AGENT_REPO_DIR:-$ROOT}"
set +e
claude -p "/ticket-queue ${TICKET}" \
  --settings "$ROOT/ops/agent/claude-settings.json" \
  --setting-sources project \
  --tools "Agent,Task,Bash,Read,Glob,Grep,Edit,Write" \
  --model "$MODEL" \
  --output-format stream-json --verbose \
  | python3 "$STREAM_LOG"
RC=${PIPESTATUS[0]}
exit "$RC"
