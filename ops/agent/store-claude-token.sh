#!/usr/bin/env bash
# Put the agent's SUBSCRIPTION token in the secret store, where the runner
# fetches it as an OPTIONAL credential.
#
#   ops/agent/store-claude-token.sh        # prompts, never echoes
#   claude setup-token | ops/agent/store-claude-token.sh -
#
# Why this exists as its own script rather than a line in the setup doc: it is
# the one secret that EXPIRES (typically ~1 year), and the one whose absence
# costs money rather than breaking anything. entrypoint.sh prints the days
# remaining on every run so the renewal is never a surprise — see
# docs/RUNNER.md § Which credential pays.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/agent/config.sh"

if [ "${1:-}" = "-" ]; then
  TOKEN="$(cat)"
else
  # -s so it never reaches the scrollback, and never a positional argument:
  # that would put it in this machine's shell history.
  printf 'paste the agent subscription token (not echoed): ' >&2
  read -rs TOKEN; echo >&2
fi
TOKEN="$(printf '%s' "$TOKEN" | tr -d '\r\n')"
[ -n "$TOKEN" ] || { echo "empty token" >&2; exit 2; }

# On stdin, never --value: an argument is visible to every process on this
# machine (ps, /proc/<pid>/cmdline) for as long as the call runs.
printf '%s' "$TOKEN" \
  | python3 -c 'import json,sys; print(json.dumps({"Name": sys.argv[1], "Type": "SecureString", "Overwrite": True, "Value": sys.stdin.read()}))' \
      "$SECRET_PREFIX/anthropic/oauth-token" \
  | aws ssm put-parameter --region "$AWS_REGION" --cli-input-json file:///dev/stdin --no-cli-pager >/dev/null
echo "stored at $SECRET_PREFIX/anthropic/oauth-token"
echo "verify with: make agent-selftest   (expect auth:subscription in the result)"
