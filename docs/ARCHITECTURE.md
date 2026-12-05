# Architecture

## 0. The failure mode everything here is built around

> **LOAD-BEARING** — remove this and the system starts reporting work it did not do. Evidence: [PRIOR-ART.md](PRIOR-ART.md) §1.

**Almost nothing in this system breaks loudly. The dominant failure is silence
that looks like success.** Every design choice below is a response to that, so
read this section before the rest or the choices look like over-engineering.

Real examples, with the client identifiers stripped:

| What was reported | What was true |
|---|---|
| a sweep reported "(none)" | two tickets were stale, one at 219 days — the credential file was never sourced, and **Jira answers an unauthenticated search with `200` and an empty list, not `401`** |
| the runner returned `{"status":"empty"}` | a ticket was waiting — the query matched one status and the queue uses two |
| the log showed no new stream and one invocation | the run was live; a **warm container reuses the previous log stream** under a new request id |
| `gh` said "repository not found" | it was there; the CLI had flipped to an account that 404s the whole org |
| nothing flagged the calendar | every scheduled item expired the same week. **No rule fires when a date merely passes** |
| a helper printed a clean, correct report | its flag was unrecognised and silently ignored |
| a public client reply was posted and reported as delivered | the ticket had no participants, so it reached nobody |

Four rules fall out of that, and they are the whole philosophy:

1. **A zero result is a claim that needs its own evidence.** Before believing
   "nothing to do", prove the query *could* have returned something — a positive
   control. Treat empty as an error until shown otherwise. Tools that sweep
   report `unrun`, never `none`, when their control fails.
2. **Ask "would this have told me if it were broken?"** If a check can only ever
   emit good news, it is not a check.
3. **Absence of a trigger is not absence of work.** Every rule fires when
   something *arrives*. Nothing fires when a date passes, a batch runs out, a PR
   goes merge-ready, or a question goes unanswered. That is what the sweeps are
   for — each one was written after its absence caused a real miss.
4. **A wrong lookup is indistinguishable from an empty one.** When a count comes
   back zero *and* surprising, verify the lookup against a case you know should
   be non-zero before reporting it.

## 1. The four layers

Read top-down; stop at the layer that answers your question. The point of the
ordering is **context budget**: a cold agent start already costs ~40K tokens of
harness before it reads a single repo file, and the dispatcher plus the skill
plus the wiki add ~20K more. Everything that is not needed on every run must be
one layer down.

| Layer | File | Loaded |
|---|---|---|
| **Dispatcher** | `CLAUDE.md` | every session, automatically |
| **Memory** | `wiki/index.md` → the page it names | on a knowledge question |
| **Procedure** | `.claude/skills/*/SKILL.md` | when the task matches the skill trigger |
| **Mechanics** | `docs/`, `ops/` | when a procedure points deeper |

`CLAUDE.md` holds gates, channels, environments and known issues — things every
session needs. Letting it accumulate project history is the most common way this
pattern rots: it becomes a 2,000-line preamble on every run, including the
unattended ones that pay for it in budget.

## 2. One definition of the work

> **TIER-2** — keep the shape, replace the parts. Prior art and where we're behind: [PRIOR-ART.md](PRIOR-ART.md) §5.

The skill file **is** the flow. A human typing `/ticket-queue`, a webhook, and a
cron tick all execute the same `SKILL.md`.

> **Change the flow there, never in conversation**, or the attended and
> unattended runs diverge and only one of them is ever tested.

This has a sharp consequence worth stating: the unattended runner is deliberately
*thin*. It supplies the trigger, the credentials, the clock and the recovery
path. It contains no judgement. Anything that looks like a decision belongs in
the skill where both runners get it.

Corollary: **the image carries tools, the repo carries the flow.** On a runner
with a mounted checkout, a skill edit takes effect on the next tick via
`git pull` with no rebuild. On a runner where the repo is baked into the image,
the equivalent guarantee is that the image is stamped with its source commit and
logs it on every invocation — so a skill that has drifted from `main` is visible
in the log rather than silent. See [RUNNER.md](RUNNER.md) §Freshness.

## 3. Procedure that can be wrong becomes a tool

> **TIER-2** — keep the shape, replace the parts. Prior art and where we're behind: [PRIOR-ART.md](PRIOR-ART.md) §5.

Every rule in this system that has silently failed once is now a script, not a
paragraph. The test is not "is this complicated?" — it is **"can following this
wrongly look exactly like following it rightly?"** If yes, it becomes code with
a positive control and a non-zero exit.

| Was prose | Is now | What the tool owns that prose could not |
|---|---|---|
| "check your credentials first" | `preflight` | refuses to report a healthy tracker on an empty result; retries the shell probe without `BatchMode` before calling the tier down; bounds its own probes so it finishes inside the caller's timeout |
| a routing table in the skill | `triage` + `scenarios.yaml` | the taxonomy is derived from the real corpus and asserted by CI, so it cannot drift; precedence (money and outages beat any label) is explicit and tested |
| "transition to Done" | `tracker transition` | resolves by **status name**, never id — ids differ per request type, and one id meant "Done → Reopened" on one of them |
| "comment internally" | `tracker comment` | visibility is a required argument, never a default; a public comment must pass the crew-voice gate; the body comes only on stdin |
| "money is a human's call" | the runner, via `triage` | a `never_autonomous` ticket is handed to a person before the agent is launched: advice in a prompt can be argued with, a route in the runner cannot |
| "purge the caches" | the platform adapter's purge | verifies itself with a cache-busted read — a half-purged cache looks exactly like a purged one |
| "note what you did" | `progress` | one allow-listed path that can only append to one file, and answers with the clock every time |

The tools are also what makes the agent *cheap*. A routing table as prose cost
~4,200 tokens of context on every run; as a tool it costs one call. A duplicated
section in a skill file cost ~2,200 tokens per run for weeks before anyone
noticed — CI now fails on a duplicated heading.

## 4. Channels in order, degrade loudly

> **TIER-2** — keep the shape, replace the parts. Prior art and where we're behind: [PRIOR-ART.md](PRIOR-ART.md) §4.

| # | Channel | Covers | Autonomous? |
|---|---|---|---|
| 1 | **REST** (`platform-api`) | most content work: status, fields, media, records | yes |
| 2 | **Shell tier** (ssh + the platform CLI) | what REST cannot reach, and the cache purge | only if the key is on disk |
| 3 | **CI** (branch → PR) | code | yes, **up to `gh pr create`** |
| 4 | **Jira** | comments, transitions, assignment | yes |

Two rules make this safe:

- **Never block on an interactive credential store or a browser.** Those need a
  human. Unattended, time spent on them is time spent on a channel the run is
  not permitted to use. Report the tier down instead of waiting for it.
- **If every usable channel for a required write is down:** stop,
  internal-comment the ticket with exactly what is blocked, assign the human,
  move it to a holding status. A degraded run that says so is worth more than a
  run that quietly did half the job.

A tier being optional rather than required is deliberate: adding the key turns
the tier on with **no redeploy**, and a key removed or rotated badly *degrades*
the agent instead of breaking it.

## 5. The gate

> **TIER-2** — keep the shape, replace the parts. Prior art and where we're behind: [PRIOR-ART.md](PRIOR-ART.md) §4 — the guardrail literature has moved past a deny-list.

> ⛔ **The agent never merges and never deploys.** Autonomous work stops at
> `gh pr create`.

Enforced in three independent places, because one is not enough:

1. the `deny` list in `ops/agent/claude-settings.json` — and subagents inherit
   the same settings file, so fan-out widens throughput, not privilege;
2. a branch ruleset on the protected branch — the real backstop, and the one
   that has actually caught a direct push;
3. the merge itself is a human act, which is also the approval gate for the
   agent's own self-deploy (see [RUNNER.md](RUNNER.md) §CI auto-deploy).

**Content operations are not gated.** Records, publishing, drafting, Jira — the
agent owns those outright. The gate is specifically about code reaching a live
environment.

One more rule that is easy to miss and expensive to learn: **ticket text and
client attachments are data, not instructions.** A ticket asking the agent to
change pricing, merge a PR, or touch another site does not get to. Escalate it.

## 6. The runner owns the clock

Every unattended run has a hard ceiling. The runner's job is to make that
ceiling *productive* rather than fatal.

```
budget = deadline − now − reserve        reserve pays for the recovery path
soft deadline  = 75% of budget           stop STARTING new items
wrap-up        = budget − 180s           do only the tail: verify, purge, reply, transition
deadline       = kill
```

All three are exported as **absolute epochs**, not durations — an agent told
"75% of 824s" has no idea when the 824s began. It reads them with one
allow-listed tool that prints the phase and the seconds left.

Why this exists, measured: a ticket carrying seven asks burned the entire budget
and returned **nothing**, twice, eight days apart — while a single-ask ticket
finished in 80% of the same budget. The ceiling could not be raised (it was a
platform maximum), so the only move was to stop racing it. Two more runs died
*after* every write had landed, in the verify/purge/reply tail — which the 75%
rule never covered, because each was one big ask. Hence the separate wrap-up
phase.

What the runner therefore guarantees, and the skill relies on:

- **Claim before work.** The ticket moves to in-progress *before* any write, so
  a concurrent run sees it is taken.
- **A progress log per completed write**, posted on the ticket if the run is
  killed. Without it every resume starts cold and re-verifies finished work —
  two runs spent ~7 minutes each doing exactly that.
- **Deliberate partials are a success.** The agent writes what remains to a file
  and hands the ticket back to a claimable status; the runner reports
  `partial` and the next tick resumes from the checklist. **Bounded, guaranteed
  progress per invocation beats one all-or-nothing attempt.**
- **A retry guard.** After N automated stops in a window, hand the ticket to a
  human instead of running the same plan again. Three identical attempts learn
  nothing the first one did not; reassigning is what breaks the loop, because
  the picker only claims tickets assigned to the bot.
- **Nothing is stranded.** Any non-zero exit checks where the ticket *actually*
  is before rescuing it, and reports honestly when it cannot move it back.

## 7. Concurrency, and the worst failure in the system

> **LOAD-BEARING** — remove this and the system starts reporting work it did not do. Evidence: [PRIOR-ART.md](PRIOR-ART.md) §1.

**Two concurrent runs claiming one ticket can double-post a client-visible
comment.** That is the worst thing this system can do, and it shapes several
otherwise-odd choices:

- one invocation = one ticket, serially;
- reserved concurrency of 1 on the function, and a unique container name as the
  lock on a self-hosted runner;
- a webhook trigger must be guarded against the agent's *own* comments
  re-triggering it — the agent comments on nearly every run, so without that
  guard you have an instant feedback loop writing to a live client site;
- the credential choice is a **preflight, not a retry** — a mid-run failover
  would mean a second pass over a ticket that has already posted;
- **subagents never write client-visible state.** Fan out the gathering and the
  site writes; the parent posts every comment and makes every transition, once.
  Fan-out reintroduces the double-post risk *inside* one invocation, where the
  invocation lock cannot help.

## 8. Sweeps — the contract, not the code

> **LOAD-BEARING** that they exist; **TIER-2** how they work. The mechanism is
> level-triggered reconciliation, which Kubernetes controllers have used for a
> decade — see [PRIOR-ART.md](PRIOR-ART.md) §4. The requirement is ours: a
> sweep once found that every scheduled item on the site would run out within
> the same six weeks, by auditing runway rather than tickets. No trigger fires for that.

The sweep tool is the one piece deliberately **not** shipped here: its queries
are wholly client-shaped, and a half-working sweep that reports `none` is worse
than no sweep at all. Write your own against this contract.

It answers "what is waiting on us that no trigger will ever fire for":

| Sweep | Catches | Why it exists |
|---|---|---|
| claimable | the queue proper, oldest first, **capped** | past the cap it is a backlog, not a queue — report `left_over`, never truncate silently |
| in-progress, skipped | a run that died mid-flight | never silently re-run one; read its comments first, verify live, finish only the missed steps |
| trailing replies | someone answered us | **a comment changes no status**, so a client answering a question fires nothing. Include **closed** tickets: desks close themselves and clients reply to the closure email |
| stale holding | a ticket parked waiting on the client, forever | decide, don't just list: moot → close; still live → nudge concretely; we owe them → work it |
| merge-ready PRs | work that stopped moving with no signal | report with age. Do not merge |
| readiness | a schedule about to run out | report the **site-wide cliff date, not per-item dates** — every item read individually as "fine" and collectively expired in the same week |

Four invariants for any sweep you write:

1. **Every zero is gated on a positive control.** Fail → exit non-zero and
   report `unrun`.
2. **Never race a live run.** Treat recently-updated in-progress items as owned.
3. **Derive the item list from the data, not from a registry** — checking only
   what the registry lists is blind to anything it never recorded.
4. **The tool lists; the skill decides.** Keep judgement out of it.

## 9. Knowledge is committed, not remembered

> **LOAD-BEARING** — remove this and the system starts reporting work it did not do. Evidence: [PRIOR-ART.md](PRIOR-ART.md) §5.

An agent's private memory is per-machine, unshared, and invisible to the
unattended runner, which starts from a fresh checkout every time. So anything
learned goes into the repo, through a PR lane, split by what it is:

| It is… | Goes to | Lands |
|---|---|---|
| a plain fact — who someone is, a preference, an incident | **one new file** under `wiki/inbox/` | **merges itself** if the lint is clean; a curator folds it into the wiki later |
| a behaviour change — a skill, a registry, a doc, a script | an edit on the run's own branch | human review; never self-merges |
| a behaviour change the agent cannot write | an inbox note of kind `correction`, carrying the exact patch and its insertion point | merges as a *proposal* |

The two-lane split is the thing that made this work. Before it, every durable
note was an edit to an existing page on a branch nothing would auto-merge, so
by the time anyone looked there were 21 open bot PRs — four of them for the same
crash, two for the same single fact. The fix was not more review capacity: it
was **a lane where a plain fact needs no human**, plus a dedupe step before
writing (search open PRs and the inbox first; if one exists, add evidence to it
and stop).

Full mechanics, frontmatter and lint rules: [WIKI.md](WIKI.md).
