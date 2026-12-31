#!/usr/bin/env bash
# Fail if a credential or a client identifier has leaked into this repo.
#
# This repo is the framework, not an engagement. Every client-specific value
# belongs in ops/agent/config.sh, .env, or a <PLACEHOLDER> — never inline. Run
# it before any publish, and in CI if you fork this per client.
#
# The point is that the list is CHECKED rather than remembered: a leak found by
# a human reading a diff is a leak found by luck.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

# Always wrong here, whatever the client.
FORBIDDEN=(
  'ATATT[A-Za-z0-9]{10,}'                 # Atlassian API token
  'sk-ant-[A-Za-z0-9_-]{10,}'             # model API key
  'ghp_[A-Za-z0-9]{20,}'                  # forge token
  'AKIA[A-Z0-9]{16}'                      # cloud access key
  'BEGIN [A-Z ]*PRIVATE KEY'              # any private key
  '[0-9]{12}\.dkr\.ecr\.'                 # hard-coded cloud account id
)

# Per-fork client strings do NOT live in this script. A committed list of the
# client's names, hostnames and people would itself be the leak it is meant to
# prevent. Put them one per line in a GITIGNORED `.whitelabel-deny` at the repo
# root instead; this script reads it if present.
CLIENT_STRINGS=()

fail=0
scan () {  # scan <label> <pattern> [extra grep flags]
  local label="$1" pat="$2"; shift 2
  local hits
  hits="$(grep -rInE "$pat" . \
    --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=__pycache__ \
    --exclude='check-whitelabel.sh' --exclude='.whitelabel-deny' "$@" 2>/dev/null)"
  if [ -n "$hits" ]; then
    echo "LEAK ($label):"
    printf '%s\n' "$hits" | sed 's/^/  /'
    fail=1
  fi
}

for pat in "${FORBIDDEN[@]}"; do scan "secret or hard-coded infra" "$pat"; done
for s in ${CLIENT_STRINGS[@]+"${CLIENT_STRINGS[@]}"}; do scan "client string '$s'" "$s" -i; done

# Per-fork deny list, gitignored. One string per line; `#` comments allowed.
if [ -f .whitelabel-deny ]; then
  while IFS= read -r s; do
    case "$s" in ''|\#*) continue ;; esac
    scan "deny-list '$s'" "$s" -i
  done < .whitelabel-deny
fi

# Ticket keys are the most common leak, because a real key names the engagement
# AND the ticket. Checking by SHAPE is what an empty string list cannot do: on
# the first pass this repo shipped two real keys in a doc and nothing noticed,
# because nothing was looking for the pattern.
KEY_OK='TIER|DESK|DELIV|CVE|ISO|SOC|RFC|HTTP|UTF|SHA|GB|KB|MB'
KEYS="$(grep -rInoE '\b[A-Z]{2,5}-[0-9]{1,19}\b' . \
  --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=__pycache__ \
  --exclude='check-whitelabel.sh' --exclude='.whitelabel-deny' 2>/dev/null \
  | grep -vE ":($KEY_OK)-[0-9]+$" || true)"
if [ -n "$KEYS" ]; then
  echo "LEAK (ticket key with an unrecognised prefix — a real key names the client):"
  printf '%s\n' "$KEYS" | sed 's/^/  /'
  echo "  Recognised prefixes: $KEY_OK"
  echo "  Genericise it, or add your placeholder prefix to KEY_OK above."
  fail=1
fi

# A committed .env is the most common way a real credential ships.
if git ls-files --error-unmatch .env >/dev/null 2>&1; then
  echo "LEAK: .env is TRACKED. It must be gitignored."
  fail=1
fi

if [ "$fail" = 0 ]; then
  echo "whitelabel check passed"
else
  echo "WHITELABEL CHECK FAILED"
fi
exit "$fail"
