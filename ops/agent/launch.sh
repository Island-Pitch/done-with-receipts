#!/usr/bin/env bash
# launch.sh: start the agent. The ONE place that knows which harness, which
# model and which model server. The unattended runner (entrypoint.sh) and the
# benchmark (ops/bench) both call it, so what you measured is what you run.
#
#   launch.sh PROMPT [extra harness arguments...]  run from the agent's working copy
#   launch.sh --check                              is this choice valid, and does the server answer?
#
#   AGENT_HARNESS    claude | pi
#   AGENT_MODEL      a model id the server knows
#   AGENT_BASE_URL   empty = Anthropic. Otherwise any server that speaks the
#                    Anthropic Messages API (POST /v1/messages); most local
#                    model servers do. Ticket text is sent there.
#   AGENT_API_KEY    that server's key, if it wants one
#
# How to choose: docs/BENCHMARK.md. Exit 2 = refused, nothing was started.
set -euo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)"
. "$ROOT/ops/agent/config.sh"
die () { echo "launch.sh: $1" >&2; exit 2; }

[ $# -ge 1 ] || die "usage: launch.sh PROMPT [harness arguments...] | --check"
BASE="${AGENT_BASE_URL%/}"
[ -n "$MODEL" ] || die "AGENT_MODEL is empty"
if [ -n "$BASE" ]; then
  case "$BASE" in
    *[[:space:]]*) die "AGENT_BASE_URL has a space in it: $BASE" ;;
    http://?*|https://?*) ;;
    *) die "AGENT_BASE_URL is not an http(s) URL: $BASE" ;;
  esac
fi

case "$AGENT_HARNESS" in
  claude) ;;
  pi)
    # LOAD-BEARING. The allow list and the guard hook are Claude Code's
    # (claude-settings.json); Pi reads neither, so it can run ANY command with
    # the desk's credentials. The benchmark has none, and a sandbox. The live
    # runner has neither, so there it is refused.
    [ "${AGENT_SANDBOXED:-0}" = 1 ] || die "pi has no permission gate, so it runs only in the benchmark (docs/BENCHMARK.md)"
    [ -n "$BASE" ] || die "pi needs AGENT_BASE_URL" ;;
  *) die "unknown AGENT_HARNESS: $AGENT_HARNESS (claude, pi)" ;;
esac

if [ "$1" = --check ]; then
  if [ -n "$BASE" ]; then   # the one call both harnesses depend on
    jq -n --arg m "$MODEL" '{model:$m, max_tokens:1, messages:[{role:"user",content:"ok"}]}' \
      | curl -sf -m 180 -o /dev/null -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' \
          -H "Authorization: Bearer ${AGENT_API_KEY:-local}" --data-binary @- "$BASE/v1/messages" \
      || { echo "launch.sh: $MODEL did not answer at $BASE/v1/messages" >&2; exit 1; }
  fi
  echo "harness: $AGENT_HARNESS, model: $MODEL, server: ${BASE:-Anthropic}"
  exit 0
fi

PROMPT="$1"; shift

if [ "$AGENT_HARNESS" = claude ]; then
  if [ -n "$BASE" ]; then
    # Neither real credential may reach someone else's server.
    unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN
    export ANTHROPIC_BASE_URL="$BASE" ANTHROPIC_AUTH_TOKEN="${AGENT_API_KEY:-local}"
    # The harness also calls small models and subagents by name. This server
    # has one model, and an unknown name is a failed call mid-ticket.
    export ANTHROPIC_DEFAULT_OPUS_MODEL="$MODEL" ANTHROPIC_DEFAULT_SONNET_MODEL="$MODEL" \
           ANTHROPIC_DEFAULT_HAIKU_MODEL="$MODEL" CLAUDE_CODE_SUBAGENT_MODEL="$MODEL" \
           CLAUDE_CODE_MAX_OUTPUT_TOKENS="${CLAUDE_CODE_MAX_OUTPUT_TOKENS:-8192}" \
           CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
    # Only what the allow list can ever permit: every other tool's schema is
    # prompt a small model has to read past.
    set -- --tools Agent,Bash,Read,Grep,Glob,Edit,Write,Skill "$@"
  fi
  # Default permission mode, NOT acceptEdits: acceptEdits approves any edit in
  # the working directory, which outranks a narrow allow list. Under -p a call
  # that is not allowed is refused, because nobody is there to answer the
  # prompt. The allow list in claude-settings.json is the whole of what the
  # agent can do.
  #
  # stream-json, not the default text output: text mode printed nothing until
  # the agent finished, so a run killed at the ceiling left an empty log, and
  # no mode recorded tokens. See ops/agent/stream-log.py.
  exec claude -p "$PROMPT" \
    --settings "$ROOT/ops/agent/claude-settings.json" \
    --setting-sources project \
    --model "$MODEL" \
    --output-format stream-json --verbose "$@"
fi

# Pi. It has no slash skills, so hand it the text Claude Code would have loaded.
case "$PROMPT" in
  /*)
    NAME="${PROMPT#/}"; NAME="${NAME%% *}"
    ARGS="${PROMPT#"/$NAME"}"; ARGS="${ARGS# }"
    SKILL=".claude/skills/$NAME/SKILL.md"
    [ -f "$SKILL" ] || die "no such skill here: $SKILL"
    PROMPT="$(cat "$SKILL")

---
Do this now, end to end, with the bash tool, for: ${ARGS:-the whole queue}.
A skill this one names is the file .claude/skills/<name>/SKILL.md; read it first." ;;
esac
PI_CODING_AGENT_DIR="$(mktemp -d)"
export PI_CODING_AGENT_DIR PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1 PI_TELEMETRY=0
jq -n --arg m "$MODEL" --arg u "$BASE" --arg k "${AGENT_API_KEY:-local}" \
  '{providers:{agent:{baseUrl:$u, api:"anthropic-messages", apiKey:$k,
    compat:{supportsDeveloperRole:false, supportsReasoningEffort:false},
    models:[{id:$m, name:$m, reasoning:false, contextWindow:131072, maxTokens:8192}]}}}' \
  > "$PI_CODING_AGENT_DIR/models.json"
exec pi -p --provider agent --model "$MODEL" --tools bash,read,grep,find,ls,edit,write \
  -ne -ns -np --no-session --mode json "$@" "$PROMPT"
