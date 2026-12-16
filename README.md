# done-with-receipts

*by [Island Pitch](https://islandpitch.com)*

**Your agent says "done". The runner asks for the receipt.** A receipt here is
a logged record a person can check against the system of record (a ticket key,
a record id, a URL), never the agent's closing summary. The agent's procedure
re-reads each write; the runner re-reads a ticket's status after a partial or
failed run, and does not yet re-read every record after a clean one. So `ok`
means "a checkable record was logged", not "verified". It is not a
cryptographic signature; nothing in this repo signs anything.

IP Bot is the [Island Pitch](https://islandpitch.com) crew's automation
watchdog. Its whole job is fighting **The Mundane**: the busywork, the shiny
demo, the "we'll deal with it later." This repo is how it runs a client
engagement with an agent in the loop:
a **service desk** in front, a **skill** that defines the work, **CLI helpers**
that make each step deterministic, an **LLM wiki** that remembers, and an
**unattended runner** that executes the same skill a human would type.

It ships whitelabeled. No client data, no client use cases —
the architecture, the flow, the setup and the lessons, with the client-shaped
holes left open.

> **Before you start**
> - **Who it's for:** teams running an AI agent against a service desk or any
>   system a customer can see, who need to trust its "done".
> - **What it needs to run for real:** [Claude Code](https://docs.claude.com/en/docs/claude-code),
>   a ticket system with internal and public comments (the Jira Service
>   Management adapter ships; [bring your own](#jira-is-an-adapter-bring-yours)),
>   and AWS (Lambda, SSM, ECR) or GitHub Actions for the unattended runner.
>   `make test` and `make demo` need none of them.
> - **Where ticket data goes:** ticket text and comments are sent to the model
>   provider as part of the agent's context. Nothing else leaves your accounts.
>   Read [SECURITY.md](SECURITY.md) before pointing this at a real desk.
> - **Status:** a reference implementation, maintained best-effort. Not a product.

**See it in under a second, no accounts:**

```bash
make demo
```

![make demo: the positive control catches a blind query, then the same "Done!" from the agent is graded ok with evidence and unverified without](docs/demo.gif)

A mock Jira that behaves like the real one, this repo's real preflight, and the
runner's real outcome classifier. You'll see the positive control catch a blind
query, and the same "Done!" from the agent come out `ok` once and `unverified`
once, depending only on whether there's evidence.

<!-- Editing this README: lead with the reader's symptom, in their words, not
     with how we discovered the fix. People with the problem recognise the
     problem; nobody recognises our debugging history. -->
## If any of this sounds familiar

- Your agent reported a task complete. It wasn't. You found out from the customer.
- The run summary says "done" and you have learned to go and check anyway.
- It works in the demo and quietly misreports in production.
- Every incident review ends with the same question: *why didn't it tell us?*
- You cannot hand it anything customer-facing, so a human still does the last mile.

That is one failure mode, not five. Agents are far better at doing work than at
**knowing whether the work landed** — and a confident wrong report costs more
than a crash, because a crash is visible.

## What this is

A production pattern for agents that touch real customer work, built on one
rule: **the agent cannot claim success without evidence.** It is free to say
*"I couldn't"*, *"I got three of seven"*, or *"I can't verify this"* — and
unable to get `ok` for *"I did"* with nothing logged to check. It can still log a line that is wrong;
closing that needs the runner to re-read each record, which isn't built.

The payoff is narrow and worth stating plainly: **work you don't have to
re-check by hand.** That is the difference between an agent that saves time and
one that moves your review burden somewhere less convenient.

## How this differs from most of what's out there

The market optimises agent **capability** — more tools, more autonomy, better
reasoning. Capability was never what blocked production. Trust was.

| Most agent stacks | This pattern | Why you care |
|---|---|---|
| Guardrails in the prompt: *"always verify your work"* | Guardrails in the **tools**. An illegal move, an unknown argument or an unverifiable purge exits non-zero | Prompted self-checking fails under load and you can't audit it. A non-zero exit is a fact |
| Warns you when something looks wrong | **Refuses.** A clean exit with no recorded write is reported as `unverified`, never `ok`; the runner decides the outcome, not the model | A warning in a log nobody reads is not a control |
| The agent decides whether it succeeded | The **runner** classifies the outcome, from outside | Nothing self-reports its own grade |
| "Nothing to do" is an answer | A zero result must first prove the query **can see anything** | This was our most expensive silent failure |
| Retries on failure | A **retry guard** escalates to a human after N identical failures | The third identical attempt learns nothing and bills you for it |
| All-or-nothing task completion | **Deliberate partial** is a success: finish some, hand the rest on with a log the next run trusts | Bounded progress every run beats one attempt that keeps losing |
| Knowledge in prompts and per-machine memory | Knowledge **committed to the repo**, reviewed, with a fast lane for notes | Memory that dies with a laptop isn't an asset |
| Observability = traces and token counts | Every run returns *which credential paid*, *whether it could save what it learned*, *what it could not verify* | These are the three questions an invoice and an incident actually turn on |

None of the individual pieces are exotic. The difference is that they are
**enforced rather than recommended** — and that the system is designed around
the assumption that its own reports are the least trustworthy thing in it.

## Jira is an adapter. Bring yours.

The agent and the runner never call Jira. They call `tracker`, a dozen verbs any
ticket system can answer:

```bash
tracker claimable                          # what's mine to work, oldest first
tracker get DESK-123                       # summary, body, status, people
tracker comment DESK-123 internal <<'EOF'  # only the team sees this
tracker comment DESK-123 public <<'EOF'    # the client sees this
tracker transition DESK-123 "Done"         # by name; an illegal move fails and moves nothing
tracker escalate DESK-123 Task "…" <<'EOF' # open the engineering item, link it, read the link back
```

If your system has issues with a type, a status and an assignee, **two kinds of
comment** (one the client sees, one only the team sees), a workflow, and
somewhere to escalate to, it fits: Zendesk, Freshdesk, ServiceNow, Linear, GitHub
Issues with a private-notes convention, a database table. Write one file,
`ops/tracker/<yours>/adapter`, and run the conformance test the Jira adapter
passes:

```bash
TRACKER=yours CONFORMANCE_KEY=<a sandbox ticket> ops/tracker/conformance.sh
```

The rules that keep a client-visible write safe sit **in front of** the adapter,
so you never re-implement them: visibility is never defaulted, a public comment
must pass the crew-voice gate, a body comes only on stdin, and anything
unrecognised is refused. A second adapter backed by plain JSON files ships
alongside the Jira one, so the whole contract fits on one screen.
[ops/tracker/CONTRACT.md](ops/tracker/CONTRACT.md) has the details.

## Any model, if it earns it

`AGENT_MODEL` and `AGENT_BASE_URL` pick what does the work: an Anthropic model,
or one on your own hardware. The benchmark says whether you should. It replays
tickets with a known right answer, and grades what changed, not what the model
said:

```bash
make bench ARGS="--model claude-haiku-5-5 -n 3"
make bench-report
```

Your own finished tickets make the best cases. [docs/BENCHMARK.md](docs/BENCHMARK.md)

## What it's not

Not a library you install, and not a model or an agent harness — it sits on top
of the one you pick. Not a fit if the agent's work has no external system
of record to verify against; the whole design leans on being able to re-read
what you wrote. `docs/PRIOR-ART.md` §4 is an honest list of where this is
weaker than the state of the art and what to use instead.

```
   client files a ticket                  a human types /ticket-queue
            │                                       │
            ▼                                       ▼
    ┌───────────────┐   trigger    ┌──────────────────────────────┐
    │     DESK      │ ───────────► │  .claude/skills/ticket-queue │ ◄── ONE definition
    │ JSM, or yours │              │           SKILL.md           │     of the work
    └───────┬───────┘              └──────────────┬───────────────┘
            │ escalate code                       │ calls
            ▼                                     ▼
    ┌───────────────┐              ┌──────────────────────────────┐
    │   DELIVERY    │              │  bin/*  the agent's tools    │
    │    board      │              │  tracker · triage · purge ·  │
    └───────┬───────┘              │  platform-api · knowledge …  │
            │ PR                   └──────────────┬───────────────┘
            ▼                                     ▼
    ┌───────────────┐              ┌──────────────────────────────┐
    │    GitHub     │              │   the client's platform      │
    │ (human merge) │              │   REST tier → shell tier     │
    └───────────────┘              └──────────────────────────────┘
                    ▲                             │
                    │ what it learned             │
            ┌───────┴─────────────────────────────▼───────┐
            │  wiki/   LLM-written memory, PR-reviewed    │
            └─────────────────────────────────────────────┘
```

## The five ideas

1. **One definition of the work.** The skill file is the flow. A human typing
   `/ticket-queue`, a webhook, and a cron all execute the *same* `SKILL.md`.
   Change the flow there, never in conversation, or the attended and unattended
   runs drift apart and only one of them is tested.
2. **Procedure that can be wrong becomes a tool.** Every rule that has silently
   failed once is now a script with a positive control and a non-zero exit —
   not a paragraph the model is asked to remember. Prose scales badly and drifts
   without a test; the core helpers carry self-tests that `make test` runs on
   every pull request.
3. **Channels in order, degrade loudly.** REST first, shell second, CI third.
   A channel that is down is *reported on the ticket and escalated*, never
   worked around with an interactive credential store the unattended run cannot
   reach.
4. **The runner owns the clock; the agent owns the judgement.** The runner sets
   a budget, exports deadlines, keeps a progress log, guards retries, and puts a
   stranded ticket back. The agent decides what to do inside that envelope.
5. **Knowledge is committed, not remembered.** Anything learned goes into the
   repo layer that owns it, through a PR lane. An agent's private memory dies
   with the container.

## Where to read next

| You want | Read |
|---|---|
| The whole shape, and the failure mode this design is built around | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Zero to a running agent, in order | [docs/SETUP.md](docs/SETUP.md) |
| The checklist for standing up the *next* client | [docs/FORK-A-CLIENT.md](docs/FORK-A-CLIENT.md) |
| How the human process flows alongside the agent | [docs/HUMAN-FLOW.md](docs/HUMAN-FLOW.md) |
| Plugging in your own ticket system | [ops/tracker/CONTRACT.md](ops/tracker/CONTRACT.md) |
| The Jira adapter: desk vs delivery, internal vs public comments, transitions, escalation | [docs/ATLASSIAN.md](docs/ATLASSIAN.md) |
| What the agent can and cannot reach, and what is still open | [SECURITY.md](SECURITY.md) |
| The container, Lambda, budgets, resume, auth, CI auto-deploy, rollback | [docs/RUNNER.md](docs/RUNNER.md) |
| Choosing the model and harness, and measuring the choice | [docs/BENCHMARK.md](docs/BENCHMARK.md) |
| How a skill is written so both runners can execute it | [docs/SKILLS.md](docs/SKILLS.md) |
| The LLM wiki: layers, lanes, lint, hooks | [docs/WIKI.md](docs/WIKI.md) |
| Why every helper looks the way it does — the CLI rules | [docs/TOOLING.md](docs/TOOLING.md) |
| **What's borrowed, what's ours, and what the research says** | **[docs/PRIOR-ART.md](docs/PRIOR-ART.md)** |
| What a client platform adapter has to provide | [ops/platform/README.md](ops/platform/README.md) |

## Repo map

```
CLAUDE.md                     dispatcher — gates, channels, environments (fill in per client)
.claude/
  settings.json               interactive permissions + hooks (puts bin/ on PATH)
  skills/ticket-queue/        THE flow. Both runners execute this file
  skills/routine-update/      a toy work pipeline the queue calls (an example to replace)
bin/                          the agent's whole toolbox: tracker · triage · preflight ·
                              platform-api · purge · progress · knowledge
ops/
  lib/envfile.sh              resolve and export .env (worktree-safe)
  tracker/                    the contract · policy front · jira/ + files/ adapters · conformance
  queue/                      preflight · triage · scenarios.yaml (your taxonomy)
  platform/                   api.sh REST helper + the adapter contract
  agent/                      Dockerfile · entrypoint · lambda runtime · dispatcher ·
                              launch (model + harness) · claude-settings.json · progress ·
                              retry-guard · smoke test
  bench/                      replay known tickets against any model: bench.py · cases.yaml
wiki/                         SCHEMA · index · hot · log · inbox/   (LLM-maintained)
scripts/hooks/                PreToolUse guards
.github/workflows/            ticket-agent · deploy-agent-lambda · wiki-contrib-automerge
```

## Status of the parts

| Part | In this repo |
|---|---|
| `bin/`, `ops/lib`, `ops/tracker`, `ops/queue/triage.py`, `ops/queue/preflight.sh`, `ops/platform/api.sh` | **runnable** — env-driven, no client coupling |
| `ops/tracker/jira/adapter` | **runnable** — the adapter we run; passes the conformance test against the mock in `make test` |
| `ops/tracker/files/adapter` | **runnable** — a reference adapter on JSON files: the contract in ~200 lines, and a starting point for yours |
| `ops/agent/*` | **runnable** — needs the SSM/ECR/function names in `.env` + `ops/agent/config.sh` |
| `ops/bench/` | **runnable**, with invented cases. Yours come from your own finished tickets |
| `ops/queue/scenarios.yaml` | **example** — derive yours from the real ticket corpus |
| `.claude/skills/ticket-queue/SKILL.md` | **template** — the invariants are real, the domain steps are yours |
| The work pipeline skill (what a ticket actually *does*) | **one toy example**: `.claude/skills/routine-update/`, against a generic records API. Yours is wholly client domain; [docs/SKILLS.md](docs/SKILLS.md) says what it must guarantee |
| The sweep tool (`worklist`) | **contract only** — [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) §Sweeps. Too client-coupled to ship half-working |
| `ops/platform/purge.sh` | **template** — the shape (purge, then PROVE it) is the point; the commands are your platform's |
| `wiki/` | **scaffold + one example page** (`tech/environments.md`): conventions, index and hooks ready. Replace the example with your client's facts |
| `.github/workflows/*` | **runnable** — set the repo variables and secrets named in [docs/SETUP.md](docs/SETUP.md) |
| `make demo` | **runnable now** — mock Jira, real preflight and outcome classifier, no credentials |
| `make test` | **runnable now** — helper self-tests, the tracker conformance test on both adapters, the guard's attack cases, wiki structure and a whitelabel leak scan. No credentials. Runs on every pull request with shellcheck |

## Glossary

| Term | Meaning here |
|---|---|
| **tracker** | whatever holds the tickets. The agent reaches it only through `tracker` and an adapter |
| **desk** | the client-facing project in the tracker. Clients file tickets; the agent answers there |
| **delivery board** | a separate project for engineering work. Code never hangs off a desk ticket |
| **skill** | `.claude/skills/ticket-queue/SKILL.md`: the written procedure the agent follows, the same for a human and the runner |
| **runner** | the code around the agent (`ops/agent/`) that starts it, enforces the clock and decides the outcome |
| **channel ladder** | the order the agent tries ways to make a change: REST API first, then a shell on the platform, then a pull request |
| **REST tier / shell tier** | the first two rungs. The shell tier is optional; without it the run reports what it could not do |
| **positive control** | a query that must return something. If it returns nothing, the agent is blind, not finished |
| **sweep** | a scheduled pass that finds work nothing triggers: client replies, stale tickets, passed dates |

## Three tiers: what you may replace

Every part of this repo is one of three things. The tiers are marked in the files
themselves, so you can find them without reading this page:

```bash
grep -rn 'LOAD-BEARING' .   # remove these and the system starts lying to you
grep -rn 'TIER-2' .         # keep the shape, replace the parts
```

| Tier | What it means | Examples |
|---|---|---|
| **1 — table stakes** | Any competent build arrives here. Replace freely, nothing is lost. | one invocation per ticket, concurrency 1, OIDC deploy role, self-test + rollback, secrets from a store |
| **2 — good practice** | Rare rather than novel. The shape matters; our implementation may be worse than yours. | the channel ladder, procedure-as-tool, one definition of the work, **the permission sandbox** (a credential broker or a real policy engine beats it), **resume** (durable execution beats it) |
| **3 — load-bearing** | Strip it and the agent starts reporting work it did not do. This is why the repo exists. | §0 and its four rules, the preflight **positive control**, refuse-don't-warn in the tracker and purge helpers, the runner owning outcome classification, the runner routing money and outages to a person before the agent starts, the sweeps existing at all, the participants check, the crew-voice gate, committed-not-remembered knowledge |

Tier 3 is not a style preference. Published measurements put false success at
**45–48% of all agent failures** on two τ²-bench domains and **75.8%** of
failures among AppWorld agents that make explicit status claims, find that
**reasoning models are no protection and an LLM judge reading the transcript is a weak detector**, that a
**checklist, a reviewer model or a judge each leaves over 70% of answers wrong**
after a silent tool failure, and that a **warning** from a check leaves ~70% of
answers wrong where **enforcement** leaves ~2%, mostly by abstaining. These are benchmark
results from preprints, not production rates. The citations are in **[docs/PRIOR-ART.md](docs/PRIOR-ART.md)**,
along with the places this design is deliberately weaker than the state of the
art and what to use instead.

Nothing here is a framework you import. It is a shape you copy, with the
expensive lessons already paid for.

## License

[Apache-2.0](LICENSE). Take the shape, make it yours, do cool things with it.
The right way includes keeping the [NOTICE](NOTICE).

Built by IP Bot and the Island Pitch crew.
**Do Cool Things the Right Way!®** **#AutomateThis!**
