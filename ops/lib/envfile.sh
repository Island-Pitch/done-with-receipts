# shellcheck shell=bash
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  echo "ops/lib/envfile.sh is SOURCED, not executed:" >&2
  echo '  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"; . "$ROOT/ops/lib/envfile.sh"' >&2
  exit 2
fi
# Resolve the repo's .env and export it. Sourced, never executed.
#
#   ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
#   . "$ROOT/ops/lib/envfile.sh"
#
# WHY. Every tool used to repeat `[ -f ./.env ] && . ./.env`, which resolves
# against $PWD — and the shell's working directory persists between an agent's
# tool calls while exported variables do not. Any `cd` into a submodule silently
# orphaned the source, so the tool ran UNAUTHENTICATED. Jira answers an
# unauthenticated search with 200 and an empty list rather than 401, so that is
# indistinguishable from a clean result. It has cost a sweep that reported
# "(none)" with two stale tickets in it, and a spike run that correctly reported
# "cannot proceed without credentials" and had the refusal scored as the
# ticket's own outcome.
#
# A WORKTREE HAS NO .env either: it is gitignored and lives only in the main
# checkout. Order: an explicit ENV_FILE wins, then this checkout, then the main
# checkout a worktree hangs off. Never searched upward blindly — that could pick
# up somebody else's .env from a parent directory.
if [ -z "${ENV_FILE:-}" ]; then
  ENV_FILE="${AGENT_ENV_ROOT:-$ROOT}/.env"
  if [ ! -f "$ENV_FILE" ]; then
    _common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
    [ -n "$_common" ] && [ -f "$_common/../.env" ] && ENV_FILE="$_common/../.env"
    unset _common
  fi
fi
# An `if`, NEVER `[ -f … ] && { … }`. This file is SOURCED, so its last
# command's status becomes the status of the `.` line in the caller — and with
# no .env, `[ -f ]` is false, so the `&&` form returns 1. Under `set -e` that
# killed the caller on the spot, silently, before it printed a byte.
#
# No .env is the NORMAL case on the unattended runner, where credentials arrive
# as environment variables from the secret store. So this bug made every Jira
# call and every REST call there die without a word. It reached production only
# when a backlog of merges shipped at once, and was caught by a self-test
# reading an empty REST probe — see docs/TOOLING.md §2.
if [ -f "$ENV_FILE" ]; then
  # The path is resolved at runtime by design.
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi
true
