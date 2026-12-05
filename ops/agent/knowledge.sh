#!/usr/bin/env bash
# The agent's only way to touch git. It stages wiki/ and nothing else, pushes
# to a NEW agent/* branch on the configured repo, and opens a pull request. A
# person merges it.
#
#   knowledge status                 what has changed under wiki/
#   knowledge save "message"         commit wiki/ changes
#   knowledge ship "PR title"        push and open the PR; the PR body on stdin
#
# WHY A WRAPPER. Raw git is a command runner: -c, aliases, hooks, --upload-pack,
# --output and a remote URL can each execute or write anywhere. And a push rule
# like `git push origin main` is a literal prefix, so `git push origin HEAD:main`
# passed it. This takes no git arguments at all.
set -euo pipefail

# Nothing from the working copy's own config can run: no hooks, no fsmonitor,
# no external diff, no pager. The credential comes from the environment at push
# time and is never written down.
G=(git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c diff.external=
   -c core.pager=cat -c credential.helper=
   -c 'credential.https://github.com.helper=!f() { echo username=x-access-token; echo "password=$GITHUB_TOKEN"; }; f')

need () { [ -n "${2:-}" ] || { echo "usage: knowledge $1 \"…\"" >&2; exit 2; }; }

case "${1:-}" in
  status)
    "${G[@]}" status --short -- wiki ;;
  save)
    need save "${2:-}"
    "${G[@]}" add -A -- wiki
    if "${G[@]}" diff --cached --quiet -- wiki; then
      echo "nothing to save: no changes under wiki/" >&2; exit 1
    fi
    "${G[@]}" commit -q -m "$2" -- wiki
    "${G[@]}" log -1 --format='saved %h %s' ;;
  ship)
    need ship "${2:-}"
    if [ "${AGENT_CAN_PUSH:-0}" != 1 ]; then
      echo "this run cannot push (see the entrypoint's probe). Put the note in an" >&2
      echo "internal ticket comment and say it needs committing." >&2
      exit 3
    fi
    [ -t 0 ] && { echo "the PR body comes on stdin (a quoted heredoc)" >&2; exit 2; }
    BODY="$(cat)"; [ -n "$BODY" ] || { echo "empty PR body" >&2; exit 2; }
    REPO="${AGENT_GITHUB_REPO:?no AGENT_GITHUB_REPO}"
    BR="agent/${TICKET:-sweep}-$(date -u +%Y%m%d-%H%M%S)"
    # An explicit URL, never a remote name the working copy could redefine.
    "${G[@]}" push -q "https://github.com/${REPO}.git" "HEAD:refs/heads/${BR}"
    gh pr create --repo "$REPO" --head "$BR" --base "${DEFAULT_BRANCH:-main}" \
      --title "$2" --body-file - <<<"$BODY" ;;
  *)
    echo "usage: knowledge status | save \"message\" | ship \"PR title\" (body on stdin)" >&2
    exit 2 ;;
esac
