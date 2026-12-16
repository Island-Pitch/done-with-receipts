#!/usr/bin/env bash
# api.sh — authenticated REST helper for the client platform. Tier 1 of the
# channel order (CLAUDE.md). ONE entry point, so secret handling stays in one
# audited place: the credential is read at call time, lives only in this
# process's memory, and is never printed, logged, or written to disk.
#
# Usage:
#   api.sh GET  /v1/records/123
#   api.sh GET  "/v1/records?search=foo&per_page=5&_fields=id,title"
#   api.sh POST /v1/records/123 '{"status":"draft"}'       # JSON in one argument
#                                       (an apostrophe inside it is '\'')
#   api.sh POST /v1/records/123 title="Anna's gala"        # or text fields
#   api.sh POST /v1/records/123 summary=- <<'EOF'          # or one long text field
#   Long text, any quotes.                                 # from stdin: the text of
#   EOF                                                    # `summary`, nothing else
#
# NOT a JSON heredoc. Claude Code refuses any command whose heredoc holds a brace
# and a quote ("Contains brace with quote character"), before this script ever
# runs, so under -p an agent told to write that way can never write anything.
# (JSON on stdin still works for everything else: scripts, pipes, other harnesses.)
#
# A body is never a PATH, because that is a file reader: `api.sh POST /x
# /proc/self/environ` sent this process's environment to the API. An argument is
# JSON or field=text, taken literally, and anything else is refused.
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
  echo "usage: api.sh METHOD PATH [JSON | field=text ... | field=-]" >&2
  echo "  read:          api.sh GET /v1/records/123" >&2
  echo "  narrow fields: api.sh GET '/v1/records/123?_fields=id,title'" >&2
  echo "  write:         api.sh POST /v1/records/123 '{\"title\": \"Anna'\\''s\"}'   (write ' as '\\'')" >&2
  echo "  long text:     api.sh POST /v1/records/123 FIELD=- <<'EOF' … EOF   (FIELD is the platform's own name for it; stdin is only its text)" >&2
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

shift 2
BODY=""
case "$(printf %s "$METHOD" | tr '[:lower:]' '[:upper:]')" in
  GET|HEAD|DELETE|OPTIONS)
     if [ $# -gt 0 ]; then
       echo "$METHOD takes a path only, got: $1 (an id belongs in the path)" >&2; exit 2
     fi ;;
  *) if [ $# -gt 0 ]; then
       BODY='{}'; STDIN_FIELD=""
       for arg in "$@"; do
         if [[ "$arg" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
           key="${arg%%=*}"; val="${arg#*=}"
           if [ "$val" = - ]; then
             [ -z "$STDIN_FIELD" ] || { echo "only one field can come from stdin: $STDIN_FIELD or $key" >&2; exit 2; }
             [ ! -t 0 ] || { echo "$key=- needs its text on stdin" >&2; exit 2; }
             STDIN_FIELD="$key"; val="$(cat)"
             [ -n "$val" ] || { echo "$key=- with nothing on stdin — refusing" >&2; exit 2; }
             # An agent read `body=-` as "the request body is on stdin" and
             # published `content=<p>…` as the text of a field named body.
             if [ "$key" = FIELD ] || [[ "$val" =~ ^[[:space:]]*(\{|[A-Za-z_][A-Za-z0-9_]*=) ]]; then
               echo "$key=- means: stdin is the TEXT of the field \"$key\", not the request body." >&2
               echo "For a field called content, say content=- and put only its text on stdin." >&2
               exit 2
             fi
           fi
           BODY="$(jq -c --arg k "$key" --arg v "$val" '.[$k] = $v' <<<"$BODY")"
         # A bare number or string is valid JSON and would merge as nonsense: objects only.
         elif jq -es 'length == 1 and (.[0] | type == "object")' <<<"$arg" >/dev/null 2>&1; then
           BODY="$(jq -cs '.[0] + .[1]' <<<"$BODY $arg")"
         else
           echo "not a JSON object or field=text: $arg" >&2
           echo "An id belongs in the path. A body is never a file path." >&2
           usage; exit 2
         fi
       done
     else
     if [ -t 0 ]; then echo "$METHOD needs a body on stdin" >&2; usage; exit 2; fi
     BODY="$(cat)"
     fi
     case "$BODY" in ''|'{}') echo "$METHOD with an empty body — refusing" >&2; usage; exit 2 ;; esac ;;
esac

# Ask first. Unattended, a write lands only on a record the ticket covers: one
# it names, one a lookup tool granted, or one this run created. Everything else
# is a question for the client, and the refusal says how to ask it. docs/CHECKS.md.
RECEIPTS="$ROOT/ops/agent/receipts.py"
case "$(printf %s "$METHOD" | tr '[:lower:]' '[:upper:]')" in
  GET|HEAD|OPTIONS) ;;
  *) python3 "$RECEIPTS" may-write "$METHOD" "$RPATH" || exit 3 ;;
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
# Many APIs answer 200 and silently drop a field they do not know, so a write to
# a misremembered name looks landed. Say which field the reply does not show.
case "$CODE:$RPATH" in
  *_fields=*) ;;      # a narrowed reply proves nothing
  2*) [ -z "$BODY" ] || MISSING="$(jq -rn --argjson sent "$BODY" --argjson got "${OUT%HTTP *}" \
        '[$sent | keys[]] - [$got | keys[]] | join(", ")' 2>/dev/null)" || true
      [ -z "${MISSING:-}" ] || echo "WARNING: the reply shows no such field: $MISSING. It may not exist; re-read the record before calling this done." >&2 ;;
esac
case "$CODE" in
  [123][0-9][0-9]) python3 "$RECEIPTS" saw "$METHOD" "$RPATH" "$BODY" <<<"$OUT" || true; exit 0 ;;
  *) exit 1 ;;
esac
