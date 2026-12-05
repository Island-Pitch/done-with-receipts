#!/usr/bin/env bash
# api.sh — authenticated REST helper for the client platform. Tier 1 of the
# channel order (CLAUDE.md). ONE entry point, so secret handling stays in one
# audited place: the credential is read at call time, lives only in this
# process's memory, and is never printed, logged, or written to disk.
#
# Usage:
#   api.sh GET  /v1/records/123
#   api.sh GET  "/v1/records?search=foo&per_page=5&_fields=id,title"
#   api.sh POST /v1/records/123 <<'EOF'                    # a body comes on
#   {"status":"draft"}                                     # stdin, never as an
#   EOF                                                    # argument or a path
#
# Stdin only, because a body that may be a PATH is a file reader: `api.sh POST
# /x /proc/self/environ` sent this process's environment to the API.
#
# Env: PLATFORM_BASE, PLATFORM_USER, PLATFORM_TOKEN (from .env or the runner).
#
# ⚠️ OUTPUT IS NOT VALID JSON. `-w '\nHTTP %{http_code}\n'` appends the status
# AFTER the body, so piping into a parser fails with "Extra data: line 2
# column 1" — which reads like a malformed API response rather than a formatting
# artefact, and costs a debugging round-trip. Strip it with `| sed '$d'` to
# parse; keep it to assert the status.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/lib/envfile.sh"

BASE="${PLATFORM_BASE:?no PLATFORM_BASE — set it in .env or the environment}"
USER_="${PLATFORM_USER:?no PLATFORM_USER}"

usage () {
  echo "usage: api.sh METHOD PATH   (a write's body on stdin)" >&2
  echo "  read:          api.sh GET /v1/records/123" >&2
  echo "  narrow fields: api.sh GET '/v1/records/123?_fields=id,title'" >&2
  echo "  write:         api.sh POST /v1/records/123 <<'EOF' … EOF" >&2
}

# Not ${2:?...}: bash prefixes that with "line NN: 2:", which reads like an
# internal error in the script rather than a usage problem with the call.
if [ $# -lt 2 ]; then
  echo "api.sh needs an HTTP method AND a path, got $# argument(s): $*" >&2
  usage; exit 2
fi
METHOD="$1"; RPATH="$2"

# An invented SUBCOMMAND is the dangerous shape, not a bad flag: `api.sh
# get-post 123` has two arguments, so it passes every arity check and reaches
# curl as the HTTP method "get-post". See docs/TOOLING.md §5.
case "$(printf %s "$METHOD" | tr '[:lower:]' '[:upper:]')" in
  GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS) ;;
  *) echo "not an HTTP method: $METHOD" >&2
     echo "This helper takes an HTTP VERB and a path. There are no subcommands." >&2
     usage; exit 2 ;;
esac

# ...and the PATH needs the same treatment, which the method check does not
# cover. `api.sh get records 123` has a VALID method, so it sailed through and
# concatenated to <base>records — which an edge answers with an HTML 400 that
# says nothing about usage. One run read that as "the API is broken" and spent
# sixteen consecutive calls permuting flags against it.
case "$RPATH" in
  /*) ;;
  *) echo "not a path: $RPATH" >&2
     echo "A path must start with '/'." >&2
     usage; exit 2 ;;
esac

if [ $# -gt 2 ]; then
  echo "api.sh takes METHOD and PATH only, got a third argument: $3" >&2
  echo "A body comes on stdin. An id belongs in the path: api.sh $METHOD ${RPATH%/}/$3" >&2
  exit 2
fi
BODY=""
case "$(printf %s "$METHOD" | tr '[:lower:]' '[:upper:]')" in
  GET|HEAD|DELETE|OPTIONS) ;;
  *) if [ -t 0 ]; then echo "$METHOD needs a body on stdin" >&2; usage; exit 2; fi
     BODY="$(cat)"
     [ -n "$BODY" ] || { echo "$METHOD with an empty body — refusing" >&2; exit 2; } ;;
esac

# `.env` first; an interactive credential store is OPERATOR-PRESENT ONLY and is
# deliberately not reached for here (CLAUDE.md § channel order). `|| true` would
# belong on such a lookup: under set -e a missing binary ends the script before
# the error below could say what is wrong.
TOKEN="${PLATFORM_TOKEN:-}"
if [ -z "$TOKEN" ]; then
  echo "ERROR: no PLATFORM_TOKEN in .env or the environment." >&2
  echo "       Unattended: internal-comment the blocker and escalate." >&2
  exit 2
fi

args=(-s -w '\nHTTP %{http_code}\n' -u "${USER_}:${TOKEN}" -X "$METHOD")
[ -n "$BODY" ] && args+=(-H 'Content-Type: application/json' --data-binary @-)
# Refuse, don't warn: a 4xx/5xx (or no response at all) exits non-zero, so a
# caller that checks only the exit status cannot mistake a rejected write for a
# landed one. The body and the HTTP line are still printed for diagnosis.
OUT="$(curl "${args[@]}" "${BASE}${RPATH}" <<<"$BODY")" || true
printf '%s\n' "$OUT"
CODE="${OUT##*HTTP }"
case "$CODE" in [123][0-9][0-9]) exit 0 ;; *) exit 1 ;; esac
