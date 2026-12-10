#!/usr/bin/env bash
# What platform-api sends, checked against a stub curl: no network, no accounts.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
printf '#!/usr/bin/env bash\ncat >"%s/sent"; printf "{\\"id\\":7,\\"t\\":\\"x\\"}\\nHTTP 200\\n"\n' "$TMP" > "$TMP/curl"
chmod +x "$TMP/curl"
export PATH="$TMP:$PATH" ENV_FILE=/dev/null PLATFORM_BASE=http://127.0.0.1:1 PLATFORM_USER=u PLATFORM_TOKEN=t
n=0; fail=0
bad () { echo "FAIL $*"; fail=1; }
sends () {  # sends WANT-JSON args... (stdin passes through)
  local want="$1"; shift; n=$((n+1)); : > "$TMP/sent"
  "$ROOT/bin/platform-api" "$@" >"$TMP/out" 2>&1 || bad "refused: $* ($(cat "$TMP/out"))"
  [ "$(jq -cS . "$TMP/sent" 2>&1)" = "$(jq -cS . <<<"$want")" ] || bad "$* sent $(cat "$TMP/sent")"
}
refuses () {
  n=$((n+1)); : > "$TMP/sent"
  "$ROOT/bin/platform-api" "$@" >/dev/null 2>&1; local rc=$?
  { [ "$rc" = 2 ] && [ ! -s "$TMP/sent" ]; } || bad "should refuse (rc=$rc): $*"
}
sends '{"a":1}' POST /x '{"a": 1}' </dev/null
sends '{"t":"Anna'"'"'s \"big\" $5 night"}' POST /x "t=Anna's \"big\" \$5 night" </dev/null
sends '{"id":7,"t":"a=b"}' PATCH /x '{"id":7}' 't=a=b' </dev/null
sends '{"t":"it'"'"'s"}' POST /x '{"t":"it\u0027s"}' </dev/null
sends '{"t":"2026"}' POST /x t=2026 </dev/null
sends '{"b":"<p style=\"x\">it'"'"'s</p>\n/etc/passwd","id":7}' POST /x '{"id":7}' b=- <<'BODY'
<p style="x">it's</p>
/etc/passwd
BODY
sends '{"a":1}' POST /x <<<'{"a":1}'
sends '{"t":"/proc/self/environ"}' POST /x t=/proc/self/environ </dev/null      # literal, never opened
refuses POST /x /proc/self/environ </dev/null
refuses POST /x @/etc/passwd </dev/null
refuses POST /x 123 </dev/null
refuses POST /x '[1]' </dev/null
refuses POST /x '{"a":1' </dev/null
refuses POST /x '{"a":1} {"b":2}' </dev/null
refuses POST /x '{}' </dev/null
refuses POST /x </dev/null
refuses POST /x b=- </dev/null
refuses POST /x a=- b=- <<<text
refuses POST /x FIELD=- <<<text
refuses POST /x body=- <<<'{"content": "x"}'
refuses POST /x body=- <<<'content=<p>x</p>'
refuses GET /x a=1 </dev/null
refuses DELETE /x 123 </dev/null
refuses get-post 123 </dev/null
refuses GET records </dev/null
warns () { grep -q 'no such field' <<<"$("$ROOT/bin/platform-api" "$@" 2>&1 >/dev/null </dev/null)"; }
n=$((n+3))
warns POST /x body=hi || bad "a field the reply does not show should warn"
warns POST /x t=hi && bad "a field the reply shows should not warn"
warns POST '/x?_fields=id' t=hi && bad "a narrowed reply should not warn"
[ "$fail" = 0 ] && echo "platform-api selftest: ok ($n cases)"
exit "$fail"
