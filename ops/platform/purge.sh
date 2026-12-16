#!/usr/bin/env bash
# Purge the platform's caches and PROVE the purge landed.
#
# This is a template: replace the purge commands with your platform's. What is
# NOT template is the shape — a purge you cannot verify is a purge you cannot
# report, and "I cleared the cache" is the easiest false claim in this whole
# system to make. See docs/ARCHITECTURE.md §0.
#
#   ops/platform/purge.sh [url-to-verify]
set -uo pipefail
# LOAD-BEARING: a purge it cannot VERIFY exits 3 and says so. "Done, go look"
# about an unverified purge is the house example of a false success.
# docs/PRIOR-ART.md §1.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/lib/envfile.sh"
. "$ROOT/ops/agent/config.sh"
# Refuse anything that is not exactly one URL. `purge.sh --dry-run` used to take
# the flag as the URL and run the REAL purge (docs/TOOLING.md §4).
{ [ $# -le 1 ] && [[ ${1:-https://} =~ ^https?:// ]]; } \
  || { echo "usage: purge.sh [url-to-verify]   (got: $*)" >&2; exit 2; }
URL="${1:-$PLATFORM_BASE}"

# Most platforms layer several caches and clearing one is not clearing the rest.
# Enumerate them explicitly so a missing layer is visible in the output rather
# than being the reason a change "did not go live".
if [ -z "${SHELL_TIER_HOST:-}" ] || ! ssh -o BatchMode=yes -o ConnectTimeout=15 \
     "$SHELL_TIER_HOST" 'echo ok' >/dev/null 2>&1; then
  # REST-only runs usually cannot purge. Say so rather than letting a summary
  # imply the change is visible — it is invisible on canonical URLs until the
  # TTL lapses.
  echo "SHELL TIER UNAVAILABLE — cannot purge."
  echo "The write is live but caches still serve the old copy until the TTL lapses."
  echo "Say this in the ticket; do NOT report the change as fully visible."
  exit 3
fi

echo "purging"
ssh -o BatchMode=yes "$SHELL_TIER_HOST" 'bash -s' <<'REMOTE'
set -x
# ponytail: replace with your platform's purge commands, one per cache layer.
# e.g. page cache, CDN, object cache, and any app-level cache version counter.
true
REMOTE

# ── Proof ─────────────────────────────────────────────────────────────────────
# A unique query string defeats any cache keyed on the URL, so this measures
# ORIGIN, not the edge. Then the canonical URL is checked for a MISS header —
# that is the one that proves the EDGE was purged, which is what a reader sees.
STAMP="$(date +%s)"
echo "origin:    $(curl -s -o /dev/null -w '%{http_code}' "$URL?cachebust=$STAMP")"
HEADERS="$(curl -sS -D - -o /dev/null "$URL" 2>/dev/null)"
CACHE="$(grep -iE '^(x-cache|cf-cache-status|age):' <<<"$HEADERS" | tr -d '\r' | paste -sd' ' -)"
echo "canonical: ${CACHE:-<no cache header — cannot verify the edge>}"
# These used to WARN and exit 0, so an unverified purge reported as a clean one.
# That is the measured difference between a warning and an enforcement: a warning
# from the same check leaves ~70% of wrong answers wrong, enforcement leaves ~2%
# (docs/PRIOR-ART.md §2). Exit codes, so a caller cannot read past it:
#   0 verified · 3 no shell tier · 4 unverifiable · 5 edge still hot
case "$CACHE" in
  *MISS*|*EXPIRED*|*"age: 0"*)
    echo "purge verified (edge re-fetched)"; exit 0 ;;
  "")
    echo "UNVERIFIED: no cache header to check. The purge may have worked; nothing here proves it."
    echo "Report it as unverified — do NOT tell anyone the change is visible."
    exit 4 ;;
  *)
    echo "NOT PURGED: the edge still reports a HIT ($CACHE)."
    echo "Readers are still being served the old copy. Say so; do not report the change as live."
    exit 5 ;;
esac
