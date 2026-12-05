# Skills — how the flow is written

A skill is the **single definition of a piece of work**. Both runners execute
the same file; nothing about the flow lives in conversation, in a workflow YAML,
or in the runner script.

## The two skills this pattern needs

| Skill | Decides | Ships here |
|---|---|---|
| **`ticket-queue`** | *which* tickets get worked, in what order, and how each one ends | yes, as a template |
| **the work pipeline** | what a ticket actually *does* to the client's platform | one toy: `routine-update`. Yours is wholly client domain |

The split matters. The queue skill is portable because queue mechanics are the
same everywhere: preflight, build a work list, triage, claim, apply, verify,
purge, report, close. The pipeline skill is where the client's data model lives,
and there is nothing honest to put in a template.

## Anatomy

```markdown
---
name: ticket-queue
description: <trigger phrases a human would actually say, plus the slash form>
allowed-tools: Bash, Read, Glob, Grep, WebFetch, Skill
---

# <one line: what this is the one definition of>

## Input            — bare invocation vs. a single key
## 0. Failure mode  — what silence-that-looks-like-success looks like HERE
## 1. Preflight     — prove the channels before touching anything
## 2. Work list     — the sweeps, and what the tool does NOT decide
## 3. Triage        — route on the ask, not the label
## 4. Per ticket    — claim → apply → verify → close the loop
## 5. Report        — and name what you did NOT do
## 6. Durable knowledge
## Guardrails       — enforced, not merely documented
```

The `description` is what makes the skill fire on a human's own words, not just
the slash command. Write the phrases people actually use ("any new tickets?",
"work the queue", "process the new items"), and say explicitly that the
unattended runner invokes it too.

## Eight rules for writing one

**1. Put the failure mode first.** §0 exists because a skill that opens with
happy-path steps gets read as a happy-path procedure. Lead with what a wrong run
*looks like* — which here is "all clear".

**2. Route on the ask, not the label.** Upstream relabels without warning. One
label arrived 23 times over 18 months while appearing in no skill and no filer,
and every one of those tickets escalated. Prefix matching is a hint; the body is
the truth. And an unprefixed ticket is **not** out of scope — it is a human
writing prose instead of a filer emitting a label, steadily ~19% of the corpus,
not a legacy pattern.

**3. Some things outrank every label.** Pricing, comps, anything touching money,
and outages. Mark them `never_autonomous` and make it **binding** — these are
the families where acting wrongly costs real money or uptime. An outage needs a
human *now*; do not queue it.

**4. When two readings conflict, escalate.** The cost of over-escalating is a
stalled queue. The cost of over-acting is a wrong write on a live client site.
Those are not symmetric.

**5. Keep the taxonomy in data, not prose.** A routing table in a skill file
drifts, costs ~4,200 tokens of context every run, and cannot be tested. Put it
in `ops/queue/scenarios.yaml`, derive it from the **real corpus** (not from what
the pipeline was designed to expect), read it with `triage.py`, and have CI
assert the tool still covers every family that occurs.

**6. Count the asks before starting.** A seven-ask ticket is not a big one-ask
ticket:

- it is the shape that kills a time-bounded runner;
- the items rarely share an outcome, so a single transition cannot express the
  result — the public comment has to group by outcome, not walk the list;
- do the independent items **in blast-radius order** (media before status before
  anything structural), so an interruption leaves a coherent partial rather than
  a half-applied one.

**7. Give the agent its clock, and permission to hand work back.** The runner
exports absolute deadlines; the skill must tell the agent to read them, keep a
progress log, and use the partial protocol. Three items done and handed back
cleanly beats seven attempted and zero landed.

**8. Verify, cache-busted, before calling anything done.** A unique query
string, a cache-miss header, and the new content actually present in the
response. *Unverified is not done* — and verify the **complaint**, not your own
write: confirming that the field you set now holds what you set it to proves
nothing about what the client was looking at.

## What the work-pipeline skill must guarantee

Whatever your domain, these are the invariants that make an unattended run safe.
They are repeated in the queue skill too, because that is where they bite.

- **Match records on stable data, never on title.** A title search cross-matches
  and invents false results. Use date+time, an id, a slug prefix — something
  that cannot collide. Exactly one match → act. Zero → check the documented
  fallback *before* concluding "new". **More than one → stop and escalate.**
- **Read the attachment yourself.** Don't trust fields an upstream filer
  inferred. Vision on the source artefact is the truth for anything the client
  cares about.
- **Never change identity-shaped fields without a human**: date, time, location,
  slug, pricing. New records are **drafts only**.
- **Check it is not already live** before applying an attachment. A client
  re-sending something they already got reads as a new request.
- **One site-wide purge, at the end, once** — not per item. Per-record saves
  purge only that record's own URL, so indexes and archives keep serving stale
  content. If the purge channel is unavailable, say so in the report rather than
  implying the change is fully visible.

## Keeping the two runners honest

- **One file, both runners.** If you find yourself explaining the flow in a
  prompt, a workflow YAML or a conversation, that is drift. Move it into the
  skill.
- **Fail CI on a duplicated heading.** Three sections once appeared twice,
  costing ~2,200 tokens per run for weeks. Nobody reads a long skill closely
  enough to notice.
- **Say in the skill which parts only run in one mode.** Five sweeps were dead
  code for the unattended agent for weeks, because every unattended path
  resolved a concrete key and single-ticket mode skips sweeps by design — and
  every run said so in its own report before anyone wired up a sweep schedule.
  Textbook §0: the failure announced itself and still read as normal.
- **Subagents: fan out gathering and site writes, never client-visible state.**
  Children inherit the same settings file, so the allow and deny lists bind them
  too — fan-out widens throughput, not privilege. The parent posts every comment
  and makes every transition, once. Keep the purge in the parent: it is
  site-wide and runs once, after the last write.
- **Fan out per independent item, not per idea.** Parallelism is nearly free
  against a wall-clock *ceiling*, which is the binding constraint there — but it
  multiplies tokens by the fan-out width, which is real money. On a runner with
  no ceiling the same trade is simply wrong.
