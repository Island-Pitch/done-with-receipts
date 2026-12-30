# shellcheck shell=bash
# The ONLY place client-specific names live. Sourced by every ops/ tool that
# needs them, and by the runner. Keep it free of secrets — those come from .env
# or the secret store.
#
# `make check-whitelabel` greps the rest of the repo for client names; if it
# finds one outside this file, that is the bug.

# Identity
AGENT_NAME="${AGENT_NAME:-ticket-agent}"        # function / container / image name
BOT_DISPLAY_NAME="${BOT_DISPLAY_NAME:-IP Bot}"  # git author name only; Jira matching uses accountId
                                                # EXACTLY — the webhook author
                                                # guard and the queue picker both
                                                # compare against it

# Jira
DESK_PROJECT="${DESK_PROJECT:-DESK}"            # Jira Service Management
DELIVERY_PROJECT="${DELIVERY_PROJECT:-DELIV}"   # Jira Software
# Statuses the picker may CLAIM. Narrower than "everything not done": see
# docs/ATLASSIAN.md §Queue status semantics. Omitting the handed-back status is
# INVISIBLE — the run reports "queue empty" and exits 0.
CLAIMABLE_STATUSES="${CLAIMABLE_STATUSES:-To Do,Waiting for support}"
HOLDING_STATUS="${HOLDING_STATUS:-Pending}"

# Cloud / runner
AWS_REGION="${AWS_REGION:-us-west-2}"
SECRET_PREFIX="${SECRET_PREFIX:-/client/ip-bot}"
ECR_REPO="${ECR_REPO:-client/${AGENT_NAME}}"
# Must match the function's configured architecture. A Mac builds arm64 by
# default; a function configured for x86_64 then dies at INIT with nothing but
# "Runtime exited" — the architecture is named nowhere in the log. image-smoke.sh
# asserts this, which is the only place the mismatch is ever stated out loud.
AGENT_IMAGE_ARCH="${AGENT_IMAGE_ARCH:-arm64}"
# shellcheck disable=SC2034  # read by the scripts that source this file
MODEL="${AGENT_MODEL:-claude-opus-5}"

# Budget. The ceiling itself is NOT configurable — it is a platform maximum.
# These only carve it up. See docs/ARCHITECTURE.md §6.
BUDGET_RESERVE_S="${BUDGET_RESERVE_S:-75}"      # pays for the recovery path
WRAPUP_RESERVE_S="${WRAPUP_RESERVE_S:-180}"     # measured tail, with margin
SOFT_DEADLINE_PCT="${SOFT_DEADLINE_PCT:-75}"    # stop STARTING new items

# Retry guard
RETRY_MAX="${RETRY_MAX:-2}"                     # automated stops before a human
RETRY_WINDOW_H="${RETRY_WINDOW_H:-6}"

# GitHub
AGENT_GITHUB_REPO="${AGENT_GITHUB_REPO:-}"      # org/repo — THIS repo
GITHUB_ORG="${GITHUB_ORG:-}"
# This client's own GitHub App. Unique across GitHub, 34 characters at most.
# Default from the repo's org: GITHUB_ORG is often left blank, and "client-"
# plus the shared default AGENT_NAME would collide on the next install.
# shellcheck disable=SC2034  # read by the scripts that source this file
_github_app_org="${GITHUB_ORG:-${AGENT_GITHUB_REPO%%/*}}"
GITHUB_APP_NAME="${GITHUB_APP_NAME:-${_github_app_org:-client}-${AGENT_NAME}}"
GITHUB_REVIEW_TEAM="${GITHUB_REVIEW_TEAM:-}"    # requested on every PR the agent opens

# Platform
SHELL_TIER_HOST="${SHELL_TIER_HOST:-}"          # empty = REST-only, by design
PLATFORM_PROBE_PATH="${PLATFORM_PROBE_PATH:-/v1/users/me}"
