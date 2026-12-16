# What's borrowed, what's ours, and what the literature says

This repo makes strong claims about how to run an unattended agent. This file
checks them against published work — including work that **contradicts** or
**predates** us — so that a reader can tell the difference between a hard-won
invariant and a habit we never questioned.

Three tiers run through the whole repo:

| Tier | Meaning | Marked as |
|---|---|---|
| **1** | Table stakes. Any competent build arrives here. Replace freely. | unmarked |
| **2** | Good practice, not yet standard. Keep the shape, change the parts. | `TIER-2` |
| **3** | **Load-bearing.** Strip it and the system starts lying to you. | `LOAD-BEARING` |

```bash
grep -rn 'LOAD-BEARING' .      # everything you must not remove
grep -rn 'TIER-2' .            # everything whose shape matters more than its code
```

---

## 1. The failure mode we built around is real, measured, and worse than we thought

`docs/ARCHITECTURE.md` §0 asserts that the central risk is **an agent reporting
work as done that was never done**, and that the mitigation belongs in the
harness rather than the prompt. Both halves now have independent support.

**Advani, "From Confident Closing to Silent Failure: Characterizing False
Success in LLM Agents"** (arXiv:2606.09863, 1 Jun 2026; FAGEN @ ICML 2026)
defines false success as *"a mismatch between the agent's natural-language claim
of completion and the programmatic environment state"* — which is §0 restated in
academic terms. Measured over 9,876 τ²-bench trajectories across 8 model
families plus 1,879 AppWorld trajectories:

- False success is **45–48% of all failures** in single-control domains (airline,
  retail) and **75.8%** of failures among AppWorld agents that emit explicit
  status claims. It drops to **3%** in dual-control telecom — where the agent
  cannot unilaterally change state.
- **LLM-as-judge monitoring does not catch it.** Across 5 judges × 5 prompt
  strategies, including a baseline given full task specifications, **no
  configuration exceeds AUROC 0.65** (0.54 on AppWorld). Judges anchor on
  *language*: trajectories rich in assertion vocabulary score **0.27–0.36 points
  more "completed"** regardless of what the tools actually returned.
- **"Reasoning models offer no protection"**: the highest false-success rate in
  the τ²-bench corpus (79%) belongs to a reasoning model.
- The judges' failure *"persists across checklist conditions, reasoning models,
  and explicit instructions to verify write operations."* **That sentence is
  about judges, not agents.** An earlier version of this file read it as a
  finding about agent-side fixes. It is not; Advani does not test whether giving
  the *agent* a checklist helps.

The agent-side evidence is in §2: SilentGuard measured a checklist, a reviewer
model and an LLM judge at 71–74% wrong against 74.0% with nothing, and the
model running the harness's own check itself at 56.2%. So the obvious fixes are
measured as insufficient, by a different paper than we first cited. This repo
does them anyway, and then assumes they failed. §0's four rules, the re-read-after-write requirement, and the
status-checked rescue path exist because the cheap mitigations do not work.

**Where we differ from the paper, honestly:** Advani recommends *lightweight,
domain-calibrated detectors as triage signals* (AUROC 0.83 on τ²-bench and 0.95
on AppWorld, about 3,300× lower latency than a judge; weak cross-domain
transfer, 0.69 zero-shot) and names independent verification only as a hypothesis — *"may be
a promising structural defense"*. **The paper does not name the harness as the
locus.** Our bet is structural rather than statistical: make the environment
answer the question instead of scoring the transcript. The dual-control result
(3% vs 45–48%) is the strongest evidence for that bet, but it is indirect, and
the paper itself notes that *"additional dual-control environments are needed to
isolate causality."* We have no detector at all, which on this evidence is a gap
worth closing, not a virtue.

→ `docs/ARCHITECTURE.md` §0 · `ops/queue/preflight.sh` · `LOAD-BEARING`

## 2. "Put it in the harness, and refuse rather than warn" is now quantified

Our write helpers refuse. `tracker transition` fails on an illegal move
instead of trying another id, and leaves the ticket where it was; `tracker count`
fails rather than return a clean-looking zero; `ops/platform/purge.sh` exits 3/4/5 and says the change is not
verifiable; every helper rejects an argument it does not recognise instead of
ignoring it. That design came from an incident, not a principle — see §6.

**Dip, Ouyang & Motlhabi, "Invariant-Aware Harness Enforcement to Protect LLM
Agents from Silent API Failures"** (arXiv:2611.20595, 16 Nov 2026; system
"SilentGuard") measures exactly this trade-off. Their framing of the problem is
almost word-for-word a finding of our own on a managed-hosting REST tier: *"An API can fail silently. It
ignores part of a request, such as a misnamed filter, yet returns HTTP 200 and a
plausible but wrong result."* They find silent failures in **11 of 15 public
research APIs, with counts inflated up to 691×**. Their results:

| Approach | Wrong answers remaining |
|---|---|
| Model-side fixes (checklist 72.3%, reviewer model 73.8%, LLM judge 71.2%) | *"models often see the problem and answer anyway"* — agents report **77.4%** of counts a judge flags |
| The model is told the harness's check and runs it itself | **56.2%** |
| A warning, plus explicit permission to answer "cannot be determined" | **18.2%** (0–59% by model) |
| **A warning from the same check** | **70.1%** |
| **Harness enforcement** (withhold the value, abstain) | **1.7%** (7 open models, from 74.0%) · **0.5%** (3 frontier models, from 70.2%) |

Their conclusion is a single sentence: **"A warning from the same check leaves
70.1% wrong, so enforcement is the key."** A warning is worth ~4 points; a
refusal is worth ~72. That is the strongest external validation of anything in
this repo, and it says the expensive part is not detecting the problem — it is
*refusing to proceed*, in code, where the model cannot talk its way past it.

Read the 1.7% carefully: it is reached by **abstaining**, not by answering
correctly, and on nine real APIs the result is weaker (89.8% → 21.3% wrong). The
permission row is direct support for §0's "I couldn't is a success state".

Their method also generalises worse than their headline suggests: on fault types
the invariants were not written for, the harness still leaves **24.5% wrong**
(down from 61.1%). Invariants only catch what you thought to assert. That is why
`ops/queue/preflight.sh` asserts a **positive control** — a non-zero count on a
query that must never be empty — rather than only checking status codes.

→ every `exit 3` / `exit 4` in `ops/` · `LOAD-BEARING`

## 3. The clock belongs to the runner, not the agent — and the paper agrees

The budget protocol in `.claude/skills/ticket-queue/SKILL.md` §3b has the agent
report its own progress, but gives the **runner** final authority: `lambda-run.sh`
re-reads the ticket's status from Jira after a declared partial, and puts it back
if the agent left it holding. We wrote that because we did not trust the agent's
self-report. We were right for a measurable reason.

**Wang, Wang & Wu, "The Unreliable Progress Bar: Can LLM Agents Reliably Report
Task Progress Throughout Execution?"** (arXiv:2609.08589, 8 Sep 2026) tests
progress self-reporting on τ²-bench and a controlled testbed, StageIF:

- Models are accurate **before** acting (90.6–99.4%) and **after** finishing
  (87.3–88.9%) — and **5.8–11.5% correct mid-task.** The gap spans **29.4–89.3
  points** across deployments; one hits 97.4% terminal accuracy against 8.2%
  mid-task.
- Of well-formed mid-task errors, **82–90% name a state the task has already
  left**, and **10–18% prematurely claim COMPLETED**.
- After completion, most deployments re-emit a report where emitting is itself
  the error — **false-alarm rates of 90–100%**.
- Prompting does not fix it: a trailing reminder buys **+9.3 points against gaps
  of 29–89**.
- Newer models close the mid-task collapse and instead *"grow conservative at the
  finish line"* — the failure moves, it does not go away.

Their recommendation, verbatim: **"agent frameworks should not control task flow
on the strength of the model's state reports alone"**, and from the conclusion:
**"Where independent task state exists, a progress report should be checked
against it, not treated as sole control authority."**

That is a precise description of the rescue path in `ops/agent/lambda-run.sh`.
The ticket status in
Jira *is* the independent task state, which is why the runner reads it rather
than believing `$AGENT_PARTIAL_FILE`.

**The uncomfortable corollary:** mid-task is exactly when our progress log gets
written. The paper says that is the least reliable moment for a model to
describe its own state. Our log records *completed writes* rather than
*percentage done*, and the stop note tells the next run to spot-check one line
before trusting the rest — but on this evidence that instruction is load-bearing
and should probably be stronger.

→ `SKILL.md` §3b · `ops/agent/lambda-run.sh` outcome handling · `LOAD-BEARING`

## 4. Where this is deliberately weaker, and what to use instead

**The gate is crude.** `ops/agent/claude-settings.json` is an allow/deny list of
command strings. The guardrail literature has moved well past this:

- Deterministic policy engines now return **four** outcomes — ALLOW, DENY,
  REQUIRE_APPROVAL, ALLOW_WITH_CONSTRAINTS — and evaluate policy **twice**, at
  submit and at dispatch, to close the race between intake and execution. AWS
  offers Cedar-based policy in Bedrock AgentCore Policy, which is a better
  mechanism than ours.
- **"guardscope: Measuring Which Actions Runtime Controls Check in LLM Agent
  Systems"** (arXiv:2611.15223) finds that a runtime control only checks the
  paths that cross it, that **5 of 15 paths bypass every design below the
  kernel**, and that **no single control provides both broad path coverage and
  agent-semantic inspection**. A deny-list enumerated by command string is
  precisely the shape that misses paths — and we have proved that on ourselves:
  a test run once reached a write channel through `ssh`, and then through a
  language interpreter, with the command-string gate none the wiser.
- **"SoK: Mapping LLM Agent Guardrails Against Real-World Incidents"**
  (arXiv:2612.06023) maps 25 research releases against 28 incident disclosures
  and finds **39 coverage gaps** — clustering in *final-reply truthfulness,
  disclosure, and task fulfilment*. That cluster is the subject matter of `ARCHITECTURE.md` §0, and it
  is the part runtime controls do **not** cover.

Our position: the gate's virtue is that it is stated in three independent
places (the dispatcher's settings, the skill's guardrails, and the repository's
branch protection) so no single bypass is sufficient. Its vice is that it
enumerates strings. If you are forking this repo and your platform offers a real
policy engine, use it instead of our deny-list and keep only the three-places
discipline.

**Resume is a poor cousin of durable execution.** Temporal, and the frameworks
built on it, serialise every step into an event log and replay it to restore an
agent to any previous state. We cannot: the state that matters lives in a
third-party tracker we do not own. So we write a progress log into the ticket and
re-derive the rest. That is strictly weaker, with exactly one advantage — the
recovery note is readable by the human who may have to finish the job. If your
state is yours, use durable execution and delete our protocol.

**Our sweeps are a reconciliation loop, badly reinvented.** `docs/ARCHITECTURE.md`
§8 presents "absence of a trigger is not absence of work" as a discovery. The
correct attribution is **level-triggered reconciliation**, the design Kubernetes
controllers have used for a decade: an event is a prompt to go look at current
state, never a message to act on, and a periodic resync covers the events you
missed. Our sweeps *are* that periodic resync. The idea is not ours; what seems
genuinely uncommon is applying it to an agent work queue, where the prevailing
pattern is still webhook-per-ticket.

→ `TIER-2`, all three

## 5. Where the shape is conventional

Worth naming, so nobody mistakes these for contributions:

- **Externalising procedure, knowledge and skills out of the weights** is the
  frontier as surveyed — **"Externalization in LLM Agents: A Unified Review of
  Memory, Skills, Protocols and Harness Engineering"** (arXiv:2604.08224, Apr
  2026) traces the progression *weights → context → harness* and puts harness
  engineering at the centre with memory, skills and protocols orbiting it. This
  repo is an instance of that survey's thesis, not a departure from it.
- **Progressive disclosure via `SKILL.md`** is Anthropic's published design for
  Agent Skills, now an open standard: discovery reads only name and description,
  the body loads on demand, bundled references load after that. Our four-layer
  knowledge map is that principle applied to a repo.
- **Context as a budget** — attention budget, context rot, "the smallest possible
  set of high-signal tokens" — is Anthropic's context-engineering guidance. Our
  "~40K harness + ~20K repo per cold start" accounting is just bookkeeping
  against it.
- **Reads fan out, writes stay single-threaded.** Our subagent rule ("fan-out
  widens throughput, not privilege; children never write client-visible state")
  is Cognition's position, including their April 2026 revision allowing multiple
  agents to contribute intelligence while writes stay single-threaded.
- **The positive control** has ancestors: the laboratory positive control, and
  the always-firing Prometheus **Watchdog** alert, where silence means the
  alerting pipeline itself is broken. What I could not find published is the
  specific form — *assert a non-zero result on a query that must never be empty,
  to distinguish "nothing to do" from "blind"*. The search for synthetic probes
  that assert on response **content** rather than status came back empty. Treat
  that as "not found", not "does not exist".
- **One invocation per unit of work, concurrency 1, OIDC deploy roles,
  self-test-and-rollback** — ordinary. See `README.md` § Status of the parts.

## 6. What no benchmark covers

Every measurement above runs on a benchmark — τ²-bench, AppWorld, StageIF. That
is the only way to get numbers, and it leaves a category of failure invisible,
because **benchmarks have no clients**.

Two rules in this repo exist for failures of that kind, and neither would ever
show up in a benchmark score:

- **A reply can be delivered to nobody, silently.** A public comment on a ticket
  with no participants reaches no one, and looks identical to one that arrived.
  One ticket sat for seven days waiting on an answer the client never received.
  Hence the participants check in `docs/ATLASSIAN.md` before any public reply.
- **Tone is part of correctness on a client-visible write.** A technically
  accurate comment in the wrong voice still damages the relationship, so the
  crew-voice gate in `tracker comment` is a checked precondition rather than
  an instruction in a prompt.

The general point: the cost of a false success is not a lost benchmark point, it
is a client who believed a report. That asymmetry is why this repo spends more
code on checking than on capability.

## Sources

Academic:
- [From Confident Closing to Silent Failure: Characterizing False Success in LLM Agents](https://arxiv.org/abs/2606.09863) — Advani, arXiv:2606.09863, 1 Jun 2026, FAGEN @ ICML 2026
- [The Unreliable Progress Bar: Can LLM Agents Reliably Report Task Progress Throughout Execution?](https://arxiv.org/abs/2609.08589) — Wang, Wang & Wu, arXiv:2609.08589, 8 Sep 2026
- [Invariant-Aware Harness Enforcement to Protect LLM Agents from Silent API Failures](https://arxiv.org/abs/2611.20595) — Dip, Ouyang & Motlhabi, arXiv:2611.20595, 16 Nov 2026
- [Externalization in LLM Agents: A Unified Review of Memory, Skills, Protocols and Harness Engineering](https://arxiv.org/abs/2604.08224) — Zhou et al., arXiv:2604.08224
- [guardscope: Measuring Which Actions Runtime Controls Check in LLM Agent Systems](https://arxiv.org/abs/2611.15223) — arXiv:2611.15223
- [SoK: Mapping LLM Agent Guardrails Against Real-World Incidents](https://arxiv.org/abs/2612.06023) — arXiv:2612.06023
- [Outcome Monitors: Recovery Affordances for Silent Tool Failures](https://arxiv.org/abs/2608.19303) — arXiv:2608.19303
- [AgentFaultBench: State-Verified Evaluation of Tool-Fault Recovery](https://arxiv.org/abs/2611.20711) — arXiv:2611.20711
- [Safe to Resume? Breaking Execution Continuity of Agent Execution via Rollback](https://arxiv.org/abs/2608.29381) — arXiv:2608.29381
- [PolicyGuide: From Guarding One Action to Guiding the Whole Workflow](https://arxiv.org/abs/2608.19861) — arXiv:2608.19861

Practice:
- [Effective context engineering for AI agents](https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents) — Anthropic
- [Building effective agents](https://www.anthropic.com/engineering/building-effective-agents) — Anthropic
- [Equipping agents for the real world with Agent Skills](https://www.anthropic.com/engineering/equipping-agents-for-the-real-world-with-agent-skills) — Anthropic
- [Agent Skills open standard](https://agentskills.io/) — progressive disclosure, three loading stages
- [Don't Build Multi-Agents](https://cognition.ai/blog/dont-build-multi-agents) and [Multi-Agents Working](https://cognition.ai/blog/multi-agents-working) — Cognition, Jun 2025 / Apr 2026
- [12-Factor Agents](https://github.com/humanlayer/12-factor-agents) — HumanLayer
- [Kubernetes controllers: loops or events?](https://speakerdeck.com/thockin/kubernetes-controllers-are-they-loops-or-events) — Tim Hockin, on level-triggered reconciliation
- [Durable AI](https://docs.temporal.io/ai) — Temporal, on durable execution for agents
- [Mastering deadman alerts to prevent silent failures](https://thenewstack.io/mastering-deadman-alerts-to-prevent-silent-failures) — The New Stack
- [The missing SRE control plane: how to govern AI agent actions in production](https://www.infoworld.com/article/4255819/the-missing-sre-control-plane-how-to-govern-ai-agent-actions-in-production.html) — InfoWorld

Comparable projects (closest in shape, none governance-equivalent):
- [MindFlock](https://github.com/andyrewlee/awesome-agent-orchestrators) — polls assigned tickets across Jira/Linear/GitHub, spawns a seeded agent session per ticket in its own worktree. Closest match on the runner.
- [vtabsquare/Enterprise-L1-ticket-resolving-automation-agent](https://github.com/vtabsquare/Enterprise-L1-ticket-resolving-automation-agent) — classify/plan/execute across ServiceNow and Jira with a policy engine deciding what may be auto-resolved.
- [vegudev/ai-ticket-triage-agent](https://github.com/vegudev/ai-ticket-triage-agent) — Jira Service Management triage directly.
- Atlassian Rovo — autonomous agent inside Jira Service Management; proprietary.

**Caveats on the citations above.** Advani is a single-author workshop paper.
SilentGuard and guardscope are recent preprints. Advani, SilentGuard, the
progress-bar paper and guardscope were re-read in full text on 2026-12-11, which
is when the misreading in §1 was found and corrected. Advani's 75.8% covers two
of four AppWorld architectures, and its 3% dual-control figure rests on one
domain and 15 cases. The progress-bar mid-task figures are two deployments, and
the newest models tested close that gap while getting worse at the finish.
SilentGuard's headline numbers are from a synthetic counting benchmark. The *Unreliable Progress Bar* authors explicitly warn
that their measurements *"are unsuitable for vendor comparison or procurement
decisions."* None of this is settled science. Re-read the sections above when
these papers reach peer review.
