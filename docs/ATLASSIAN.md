# Atlassian — the Jira adapter's field notes

`ops/tracker/jira/adapter` is the transport behind `tracker` for Jira Service
Management. This page is *why* it does what it does: two projects, one identity,
and a short list of things that are silent when done wrong. The contract it
implements, and that your own adapter would, is
[ops/tracker/CONTRACT.md](../ops/tracker/CONTRACT.md).

## The two-project split

| Project | Type | Who writes there |
|---|---|---|
| **`<DESK>`** | Jira **Service Management** | the client files; the bot works and answers |
| **`<DELIVERY>`** | Jira **Software** | all engineering work: code, PRs, pipeline and agent changes |

⛔ **Never attach code work to a desk ticket.**

This is not tidiness. The desk is **client-shared**: a client reading it must
not be sent into a code review, and a desk ticket carrying engineering detail
either leaks implementation noise or buries the client narrative. So:

```
DESK-123  the client's story        ──link──►  DELIV-45  the engineering story
    │                                              │
    │ remote-links to DELIV-45                     │ remote-links to the PR
    ▼                                              ▼
 (client reads this)                          (the PR, branch and title
                                               carry DELIV-45, never DESK-123)
```

**Ownership splits and stays split.** The bot keeps the desk ticket and answers
the client; the engineer keeps the delivery issue and the code. Do **not**
reassign the desk ticket to the engineer because the code is theirs — that gives
one person two tickets for one job and leaves nobody holding the client.

**Closing order matters.** Delivery goes `Done` first; then support verifies
live and closes the desk ticket with a public reply. Closing the desk first
tells the client something shipped that has not.

`In Review` is where a written-and-PR'd change sits, **not `Done`** — the deploy
gate means merged-and-verified is the bar, and marking it early makes the
merge-ready sweep blind to it.

## Three things that are silent when wrong

`tracker escalate` reads its own work back because each of these looks
identical in the API response whether you got it right or not.

1. **The issue-link direction is inverted from how it reads.** `inwardIssue` is
   the one that takes the *outward* phrasing. So `inward=DELIV, outward=DESK`
   yields "DESK **is escalated to** DELIV". Backwards looks the same in the
   response, so the adapter reads the link back from the desk ticket and
   `escalate` fails unless it is there.
2. **The Jira GitHub app scans branch names, commit messages and PR titles —
   never the PR body.** A PR carrying the key in its body alone links to
   nothing. Put the **delivery** key in the branch name and the PR title.
3. **The two remote links point at different things on purpose.** Delivery → the
   PR. Desk → the delivery issue. See the client-shared rule above.

## Comments: internal by default

> **LOAD-BEARING** — remove this and the system starts reporting work it did not do. Evidence: [PRIOR-ART.md](PRIOR-ART.md) §6 — the voice gate is a checked precondition, not a prompt.

A JSM project is client-shared, so the default must be the safe one.

```bash
tracker comment DESK-123 internal <<'EOF'
Asks counted: 3. Working 1 of 3.
EOF
tracker comment DESK-123 public <<'EOF'
Hi Sam, the banner is live: https://example.test/events. Thanks for the photos!
— The crew
EOF
```

**An internal note on a team-managed JSM project is the Service Desk API's
`public:false` flag**, not classic role or group comment visibility — which is
rejected there. So the adapter posts desk comments through the Service Desk API.

⚠️ **That endpoint serves JSM projects only, and its error lies.** A delivery
key returns *"The service project you are trying to view does not exist."* The
issue and the credentials are both fine; it is the wrong API. So the adapter
uses the standard endpoint for any other project, where every comment is
internal and a `public` one is refused. It converts blank-line-separated text
into real paragraphs both ways, so a pasted patch is not collapsed onto one line.

### Two argument traps, and why the contract has no defaults

The helpers `tracker` replaced each had one of these, both on a client-visible
path:

- **Visibility was an env var.** A run once wrote `comment.sh KEY "…" PUBLIC=1`
  intending a customer reply; the positional was silently discarded, the comment
  posted **internal**, and the run reported that the client had been told. That
  is why visibility is now a **required positional** with no default.
- **An empty body read stdin.** `comment.sh KEY ""` fell through to `cat` and
  **blocked on stdin forever**: unattended, a hang until the kill. That is why a
  body now comes **only** on stdin, and a terminal or empty stdin is refused.

### Public comments have a voice, and it is checked

A public comment speaks as the crew: **"we", never "I"**; address the client by
first name; say what changed in their words; include the live link; no tooling
talk; a fixed sign-off on the last line. The helper **rejects** a public comment
containing `I`/`I've`/`I'm`/`I'll` or missing the sign-off. Rewrite it, don't
bypass it — both rules were added after real comments shipped without them.

## Participants — the reason a public reply can reach nobody

> **LOAD-BEARING** — a public reply to a ticket with no participants is
> delivered to nobody, silently, and looks identical to a delivered one. One
> ticket sat seven days waiting on an answer the client never received. No
> benchmark contains this failure, because benchmarks have no clients:
> [PRIOR-ART.md](PRIOR-ART.md) §6.

⚠️ **Check participants before relying on a public comment to deliver.**

- Request participants is a **custom field**; look up its id against
  `/rest/api/3/field` on *your* instance. A guessed id returns **no field at
  all, silently**, so every ticket looks like it has nobody on it.
- The other reliable read is the service-desk endpoint:
  `/rest/servicedeskapi/request/<KEY>/participant`.
- A ticket **forwarded by a colleague** has that colleague as reporter and often
  **no participants at all**. A public reply there is delivered to nobody,
  silently, and looks identical to a delivered one. One ticket sat 7 days
  waiting for an answer to a question the client never received.
- If participants are empty: say so internally and ask a human to add them.
  **Adding a participant yourself emails the client**, so it needs authorisation.

Don't over-apply this. Tickets filed by the bot's own upstream filer have zero
participants *and* still reach the requester by email. The check is for when the
reader you need is not the one the desk already notifies.

## Transitions: never hardcode an id

> **LOAD-BEARING** — remove this and the system starts reporting work it did not do. Evidence: [PRIOR-ART.md](PRIOR-ART.md) §2 — refuse, never retry with a different id.

```bash
tracker transition DESK-123 "In progress"   # by TARGET STATUS NAME
tracker transitions DESK-123                # legal moves from here, changes nothing
```

**A desk has one workflow per request type and their ids do not agree.** On one
request type there is no holding status at all, and the ids `131`/`141` mean
*Done → Reopened* / *Reopened → Done* — fire `131` there expecting to close a
ticket and you **reopen a finished one instead**. An id table cannot be written
down correctly; resolving by name can.

- **A non-zero exit means the move is not legal from the current status.** Stop and
  report it with the legal set the tool prints. Never fire a different id.
- Some request types have no in-progress→done path: finished work there ends by
  handing back for validation. `transitions` shows that rather than you
  having to recall it.
- Match **case-insensitively, on any identifier the tool prints** (target
  status, transition id, transition name). An exact-match-on-status matcher
  refused `"In Progress"` against a legal `"In progress"` over one capital, then
  refused the id and the name — all three values from the table its own error
  message had just printed. Printing a value and rejecting it is worse than an
  unhelpful error.
- **Unknown arguments are refused, never ignored.** An unrecognised argument
  was once ignored in silence *on a write path*, so `DRY_RUN=1 transition.sh …`
  fired a **real** transition on a live client-visible ticket. `tracker` refuses
  any flag and any extra argument.

## Queue status semantics

Which statuses are claimable is a design decision, not a detail:

| Status | Claimable | Why |
|---|---|---|
| To Do | ✅ | fresh |
| Waiting for support | ✅ | the client answered, or a human handed it back — ours again |
| In progress | ❌ | a run owns it. Re-claiming risks a double-posted client comment |
| Pending / Waiting for customer | ❌ | waiting on the client, not on us |
| Escalated | ❌ | needs a human by definition |

Two traps:

- ⚠️ **Omitting "waiting for support" is invisible.** The run reports "queue
  empty" and exits 0, which looks exactly like a genuinely idle queue.
- ⚠️ **Don't add `assignee IS EMPTY` without a loop guard.** An unassigned
  ticket that routes to "do not touch" gets claimed every tick, routed, returned
  to To Do, and claimed again — one whole invocation burned per tick, forever.
  An auto-assign rule on arrival is the better answer.
- **A comment changes no status.** Status alone cannot see a *conversation*, so
  "someone answered us" needs its own query: the bot has commented before **and**
  the newest comment is by someone else. Include **closed** tickets — desks close
  themselves and clients reply to the closure email. Include stale in-progress
  ones, but only stale: anything updated inside the ceiling may still be running.

## Automation rules

| Rule | Trigger | Condition |
|---|---|---|
| assign → run | work item assigned | `project = DESK AND assignee = "<BOT>"` |
| reply → run | work item **commented** | `project = DESK` **AND** comment author **≠** `<BOT>` |

Jira allows **one trigger per rule**, which is why "someone replied" is a second
rule rather than an extra trigger on the first.

⚠️ **The author guard is load-bearing.** Without `author != BOT` the agent's own
client-visible comments re-trigger it, and it comments on nearly every run — an
instant feedback loop writing to a live client site. Verify that condition
survives any edit to the rule.

⚠️ **Enabling a webhook does not replace a poll, it races it.** Both would claim
the same ticket; the one-at-a-time concurrency limit is what stops them
double-posting, not the design. Decide which is primary before enabling both.

**Duplicate fires are safe** when the rule fires regardless of status: only
claimable tickets are claimable, and the agent flips the ticket to in-progress
before any work, so a second fire finds it taken and stops.

## Identity

One bot identity for all Jira work (`<BOT>@<agency>.com`), with an API token
read from `.env` at call time and **never printed, logged, or written to disk**.
Comments appear as the bot, which is what makes the author guard above possible
and what lets a human tell at a glance who said what.
