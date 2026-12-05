#!/usr/bin/env bash
# Prove the IMAGE is sound before it can reach the queue.
#
# Runs entirely locally — no secret store, no Jira, no platform. It answers the
# questions a deploy cannot: is the CLI in there, is the skill in there, does
# the bootstrap parse, is the architecture right. Every one of these has broken
# a deploy at least once, and each failed in a way the platform reported as a
# generic invocation error.
#
#   ops/agent/image-smoke.sh [image-tag]
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/agent/config.sh"
IMG="${1:-$AGENT_NAME:local}"
fail=0
check () { printf '  %-46s' "$1"; shift; if out="$("$@" 2>&1)"; then echo "ok"; else echo "FAIL"; printf '%s\n' "$out" | sed 's/^/      /'; fail=1; fi; }
run () { docker run --rm --entrypoint /bin/sh "$IMG" -c "$1"; }

echo "smoke-testing $IMG"
check "image exists"                  docker image inspect "$IMG"

# arm64 vs x86_64. A Mac builds arm64 by default; a serverless function
# configured for x86_64 then fails at INIT with nothing but "Runtime exited" —
# no mention of architecture anywhere in the log.
check "architecture is $AGENT_IMAGE_ARCH" \
  sh -c "docker image inspect -f '{{.Architecture}}' '$IMG' | grep -qx '$AGENT_IMAGE_ARCH'"

check "agent CLI present"             sh -c "run 'command -v claude'"
check "agent CLI runs"                sh -c "run 'claude --version'"
check "python3 present"               sh -c "run 'command -v python3'"
check "jq present"                    sh -c "run 'command -v jq'"
check "git present"                   sh -c "run 'command -v git'"
check "repo baked in"                 sh -c "run 'test -f /repo/CLAUDE.md'"
check "queue skill baked in"          sh -c "run 'test -f /repo/.claude/skills/ticket-queue/SKILL.md'"
check "settings file baked in"        sh -c "run 'test -f /repo/ops/agent/claude-settings.json'"
check "settings file is valid JSON"   sh -c "run 'python3 -c \"import json;json.load(open(\\\"/repo/ops/agent/claude-settings.json\\\"))\"'"
check "bootstrap parses"              sh -c "run 'bash -n /usr/local/bin/lambda-bootstrap.sh'"
check "runner parses"                 sh -c "run 'bash -n /usr/local/bin/lambda-run.sh'"
check "entrypoint parses"             sh -c "run 'bash -n /usr/local/bin/entrypoint.sh'"
check "HOME is writable"              sh -c "run 'touch \$HOME/.smoke && rm \$HOME/.smoke'"
# The image records the repo commit it was built from, so a stale deploy is
# visible without reading build logs.
check "build sha recorded"            sh -c "docker image inspect -f '{{.Config.Env}}' '$IMG' | grep -q AGENT_REPO_SHA="

[ "$fail" = 0 ] && echo "all checks passed" || echo "SMOKE TEST FAILED — do not deploy"
exit "$fail"
