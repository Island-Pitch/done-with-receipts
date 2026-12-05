#!/usr/bin/env bash
# The runner's verdict on an agent run that exited 0. Sourced by
# ops/agent/lambda-run.sh, and by scripts/demo/run.sh so the demo shows the real
# classifier, not a copy of it.
#
# Needs from the caller: say, result, tracker, TICKET, ROOT,
# CLAIMABLE_STATUSES, AGENT_PARTIAL_FILE, AGENT_PROGRESS_FILE.
#
# LOAD-BEARING: the RUNNER classifies the outcome, re-reading the ticket's real
# status from Jira rather than believing the agent's own claim. Published
# guidance agrees almost verbatim: "agent frameworks should not control task
# flow on the strength of the model's state reports alone."
# docs/PRIOR-ART.md §3.
outcome_after_clean_exit () {
  # A DELIBERATE partial is a SUCCESS, not a failure. The agent writes this file
  # when it stopped on purpose with items remaining, having already handed the
  # ticket back to a claimable status and recorded its progress. The next tick
  # resumes from that checklist instead of restarting — which is the whole
  # point: bounded, guaranteed forward progress per invocation beats one
  # all-or-nothing attempt that keeps losing a race it cannot win.
  if [ -s "$AGENT_PARTIAL_FILE" ]; then
    LEFT="$(head -c 300 "$AGENT_PARTIAL_FILE" | tr '\n' ' ')"
    say "$TICKET partially done — stopped cleanly with work remaining: $LEFT"
    CUR="$(tracker status "$TICKET" 2>/dev/null || echo '?')"
    if grep -qiF ",$CUR," <<<",$CLAIMABLE_STATUSES,"; then
      result partial "$TICKET" "progress made; $CUR, next tick resumes: $LEFT"
    else
      # It said partial but left itself holding the ticket — the next tick would
      # skip it and the work would stall silently. Put it back.
      say "::error:: $TICKET left in '$CUR' after a partial — returning it so the next tick can resume"
      if tracker transition "$TICKET" "${CLAIMABLE_STATUSES%%,*}" >/dev/null 2>&1; then
        result partial "$TICKET" "progress made; returned to ${CLAIMABLE_STATUSES%%,*}: $LEFT"
      else
        result partial "$TICKET" "progress made but STUCK in '$CUR' — needs a human: $LEFT"
      fi
    fi
    return 0
  fi
  # EVIDENCE CHECK (docs/PRIOR-ART.md §1). A confident completion claim with no
  # recorded write is the exact population false success concentrates in: 45-48%
  # of agent failures on two benchmark domains (75.8% among agents that make
  # status claims) are a completion claim against an unchanged environment,
  # and no LLM judge detects it better than AUROC 0.65 — so asking the model
  # again is not the answer. The harness can at least ask "where is the write?".
  #
  # This LABELS rather than fails: we cannot know this run is wrong, and a
  # reply-only ticket legitimately lands here. `unverified` means LOOK, not
  # BROKEN — a triage signal, which is what the literature recommends.
  if [ ! -s "${AGENT_PROGRESS_FILE:-}" ]; then
    say "$TICKET reported complete having logged NO completed write — labelling unverified"
    result unverified "$TICKET" "exited 0 but logged no completed write; confirm before trusting (docs/PRIOR-ART.md §1)"
    return 0
  fi
  # The agent said it could not verify something. Believe it: that is never ok.
  if grep -q ' UNVERIFIABLE: ' "$AGENT_PROGRESS_FILE"; then
    say "$TICKET finished with an UNVERIFIABLE step logged — labelling unverified"
    result unverified "$TICKET" "exited 0; the agent logged a step it could not verify"
    return 0
  fi
  # ponytail: ok means "evidence was logged and nothing was flagged", not "the
  # runner re-checked every record". Re-reading each named record is the upgrade.
  say "$TICKET completed"
  result ok "$TICKET" "completed"
}
