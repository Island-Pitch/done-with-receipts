# Checks: a rule the agent must follow every time is a tool

A skill is a page of sentences. An agent follows most of them most of the time,
and the ones it drops are the ones that cost a client's trust: it writes to a
page nobody asked about, closes a ticket it has not finished, or sends a reply
full of its own plumbing. We tested this the direct way. The rules were written
into the skill as plainly as we could write them, and run against a benchmark of
completed tickets on a small local model and on a frontier model. **Both models
dropped the same rules in the same places.** The sentences helped where they
pointed at a lookup tool and did little where they only said "ask first" or
"finish first".

So those rules are not sentences here. Each one is a refusal inside a tool the
agent already has to use, and the refusal says what to do instead. The agent
cannot forget a rule it runs into.

## The checks

They all live in one file, `ops/agent/receipts.py`, and are called by the two
tools every write and every reply already go through. They are on whenever the
runner sets `TICKET` and `AGENT_RECEIPTS_FILE` (the unattended runner does). A
person at a terminal is not gated, except for the reply wording.

| Check | Where it fires | Refuses when |
|---|---|---|
| **Ask first** | `platform-api`, before any write to an existing record | the record is not one this ticket covers |
| **Finish first** | `tracker transition` into a status in `DONE_STATUSES` | something the ticket owes is not written; a lookup could not check something and the crew has not been told in an internal comment; a question the client must answer is still open; a record the run created is still a draft; the client has not been told |
| **Tell them first** | `tracker transition` into a status in `WAITING_STATUSES` | the run changed the platform and the client has heard nothing; it created a draft and the reply does not ask for the yes (unless `DRAFT_APPROVER=crew`); a lookup said the client must be asked and the reply has no question |
| **Ask, don't escalate** | `tracker transition` into a status in `ESCALATE_STATUSES` | no lookup put the ticket on hold (a question goes to the client; a blocked run hands back) |
| **Say it plainly** | `tracker comment KEY public` | over `REPLY_MAX_WORDS` (a paragraph that asks a question is not counted); tooling words; the reader's name is missing; two or three pages changed and one has no link; a link the platform never handed over (a draft's own link included); a published change with no link to it |

A refusal exits 3 and prints, on one screen, what was refused, why, and the
exact next command. That text is the instruction the agent acts on, so write a
refusal the way you would brief a new hire, and never as an error code.

**A ticket covers** the records it names (its text and the requester's
comments), the records the run created, and whatever the client's own lookups
say go with them. Once the requester has replied to a question the agent asked
in public, the next run may write what they agreed to.

## The receipts

`platform-api` appends one line per call to the receipts file: what it wrote
(record, fields) and every link the platform returned. The checks read only
that file and the ticket. They never trust what the agent says it did. The
agent cannot edit it: nothing on its allow list can write a file, and the
runner starts each ticket with an empty one.

## The client's half: lookups that feed the checks

The framework cannot know that a weekly series has a second page, or that one
kind of request always needs a person. Your wiki does. A fork turns that
knowledge into **lookups**: small scripts of the client's own that work out an
answer and tell the checks, with three verbs the agent itself cannot call (they
are not in `bin/`, so they are not on its allow list):

```bash
python3 ops/agent/receipts.py grant ID "why"               # this record goes with the ticket too
python3 ops/agent/receipts.py owe   ID FIELD VALUE "why"   # ...and this write must land before it closes
python3 ops/agent/receipts.py hold  "why"                  # a person decides this one: no write, no close
python3 ops/agent/receipts.py ask   ID FIELD VALUE "question"   # the client decides this write
python3 ops/agent/receipts.py reader NAME                  # who the reply is for; it must use the name
python3 ops/agent/receipts.py note  "one line"             # the next command, or a thing to flag
python3 ops/agent/receipts.py gap   "what was not checked"  # the lookup could not look: the crew must be told
```

**`ask` is a question that carries its own follow-through.** While it is open
the ticket cannot close and cannot wait without the question in the public
reply. The hook runs again on the next run; if the client has answered, the
same `ask` becomes an owed write (an answer that starts with a "no" drops it).
The run that resumes a ticket therefore does not have to work out what the
"yes" was for: it is told, and it cannot close without doing it. Make the hook
find the same record on both runs (on the second, the first change has landed,
so look for what your own question named).

**`gap` is a lookup saying "I could not look".** Its data was missing, empty
or out of date, so it has no answer, which is different from the answer being
"none". The brief tells the agent what was not checked, not to guess, and not
to ask the client about it. The ticket then cannot close until the agent has
left an internal comment, so a person finds out. A scope hook that exits
non-zero records a gap by itself: a hook that crashed has scoped nothing, and
silence would read as "nothing else goes with this ticket".

**`owe ID FIELD * "why"` means "this field must be updated", value unknown.**
Use it when the hook knows a field has to change but the new text is the
agent's to write (page copy from an attachment). The brief prints it as
"update FIELD". `~text` as the value means "must contain text".

**`note` is also how the hook hands over the reply.** A weaker model follows a
line it is given far more reliably than it works out what a reader would want
to know. When the hook already knows a fact the reader should hear (an existing
record was reused instead of a second one made, a shared page will not show the
change yet and why, what was left untouched), write it as
`note "Put in your public comment: ..."`, with any link already resolved. Hand
over facts and their order, not finished sentences, so the voice stays the
agent's. A note is not enforced; anything that must happen is an `owe`. This
was measured too: a field that had to be refreshed on every ticket of one kind
was handed over as a note, and a frontier model and a small one both skipped
it. As `owe ID FIELD *` it holds. Keep `note` for judgement calls.

**`brief KEY` prints all of it back** as lines the agent can follow: who to
reply to, what must be done, what may be changed, what to ask. `triage` ends
with it. This matters most for a small model: it follows a line it was handed
far more often than a rule it has to derive from a skill, and the checks then
hold it to that line. The brief ends by saying its lines are the minimum, not the
whole job. That sentence was measured: without it a small model did only the
listed lines and closed, skipping the rest of the procedure.

`VALUE` is an exact value, `~regex`, or `*` for any value.

There are two places a lookup runs:

1. **The scope hook, `ops/queue/scope KEY`.** If it exists, the checks run it
   once per ticket, before the first write or close, whether or not the agent
   remembered to look anything up. Put here everything that can be worked out
   from the ticket and the platform alone. This is the strong form: the rule
   holds even on a run where the agent skipped the skill.
2. **A lookup the agent calls from `bin/`**, for the cases that need the
   agent's own reading (for example, whether an attachment is meant for one
   record or for a whole series). It prints what it found and the exact next
   command, and grants only on the answer the agent gave it.

`triage` already calls `hold` for a ticket it routes as never autonomous.

### Rules for a lookup

- **Grant narrowly.** Grant the one record the rule names. A lookup that
  grants everything it lists has removed the check.
- **Owe only what is not already true.** Read the platform first. A ticket
  resumed after the client's answer has usually done its first write already.
- **Do the comparison in the tool.** Which date is next, which record is the
  parent, whether a time is inside the window: models get these backwards.
  Print the conclusion and the command, never the raw table and a rule.
- **Say when the answer is "leave it alone".** That line is what stops the
  agent from going to look for another way.
- **"I could not look" is not "there is none".** A lookup whose own data is
  missing, empty or out of date must say so, loudly, in words that cannot be
  read as "no match". Then it tries a second source if a cheap one exists
  (ask the live platform itself). Failing that, it tells the agent what to do:
  do the ticket's own record, do not ask the client about the gap, and note
  internally what was not checked. Record it with `gap "what"` and the checks
  hold the agent to that last part. We learned this the expensive way. A lookup
  with an empty list answered "no match", the checks refused a write the agent
  would have made unaided, and the agent asked the client instead: results
  were worse than with no checks at all. The lookup's `--selftest` must
  include the empty-source case.
- **Have the write tool hand back the link.** The reply check allows only
  links the platform returned in this run, so a write that returns the record's
  link makes the right link the easy one.

## Deriving the lookups from a wiki

`.claude/skills/build-checks/SKILL.md` is the procedure. It reads the wiki, the
incident log and the completed tickets, lists every rule a run has broken or
could break, and sorts each into one of five shapes: a record that goes with
another (`grant`), a write that must also happen (`owe`), a write the client
must agree to first (`ask`), a request a person decides (`hold`), or a word a
client should never read (`REPLY_TOOLING_WORDS`).
Run it when you fork, and again whenever an incident teaches a new rule.

## Settings

All in `ops/agent/config.sh`:

| Setting | Default | Meaning |
|---|---|---|
| `DONE_STATUSES` | `Done,Resolved,Closed` | statuses that claim the work is finished |
| `WAITING_STATUSES` | `$HOLDING_STATUS` | statuses that leave the ticket waiting on someone |
| `ESCALATE_STATUSES` | empty | statuses that hand a ticket to the crew; only a held ticket may go there |
| `REPLY_MAX_WORDS` | `150` | word limit for a public reply; links and question paragraphs not counted |
| `REPLY_TOOLING_WORDS` | empty | a regex of this platform's own jargon, added to the built-in list |
| `ASK_FIRST_HINT` | empty | one line shown with an ask-first refusal: the lookup to try before asking |
| `DRAFT_APPROVER` | `client` | who lets a draft the agent created go live. `client`: the reply must ask for their yes. `crew`: it goes live after the crew's review, so the reply says that and asks nothing. Either way the ticket cannot close while the draft is unpublished, and a draft's link is never sent |

## What a check cannot do

- **It cannot make the agent ask about a record it never touches.** Ask-first
  fires on a write. An agent that leaves a related page alone and closes the
  ticket has passed every check. If the wiki says a second record always needs
  a decision, write that as a lookup that owes a question, or accept the gap.
- **A check that is too strict turns a correct write into a question.** A
  record the ticket really did cover, but no lookup granted, comes back as
  "ask the client". That is the safe direction, and it still costs the client a
  round trip. Every refusal you add needs the case that proves it fires and the
  case that proves it stays quiet.
- **A question mark does not mean the ticket is waiting.** The first version
  of finish-first refused to close any ticket whose reply contained a question.
  A frontier model ends a finished reply with an offer ("prefer the shorter
  title? say the word"), and the rule parked a quarter of its correct runs. It
  was removed. Whether a question blocks the work is a judgement a pattern
  match cannot make; only the draft case, where the platform itself says the
  work is waiting, is checked.
- **Record ids are matched as whole tokens in the ticket's text.** A two- or
  three-character id can collide with a number in the prose.
- **The link check needs links.** If your platform's replies carry no link
  field, either add one in your write tool or set the check aside.

## Proving a check earns its place

Run the benchmark twice, with and without the check, on the same tickets and at
least three rounds each, and on two models if you can: one small, one frontier.
Keep a check only if it moves matches up without moving a previously correct
ticket into "asked when it should have acted". A check both models benefit from
is a real rule. A check only the small model needs is usually a missing lookup.

**Test on tickets you did not tune on.** Hold some completed tickets back while
you write the lookups, then replay them with the data as it stood on each
ticket's date. A lookup always has its data on the tickets it was built from;
the held-back ones are where an empty or stale source shows up.

**Check the sandbox before blaming the agent.** Every record a lookup can name
must exist in the test sandbox. If one is missing, the write fails and the run
is scored as the agent's fault.
