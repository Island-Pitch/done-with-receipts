# The unattended runner

One image, two targets, one skill.

```
             ┌─ container target ──────────────────────────────────┐
  cron  ───► │ entrypoint.sh    repo bind-mounted, git pull/tick   │
             └────────────────────────────────────────────────────┘
             ┌─ serverless target ────────────────────────────────┐
 webhook ──► │ dispatch.py → lambda-bootstrap.sh → lambda-run.sh  │
   cron  ──► │                repo BAKED at /repo                 │
             └────────────────────────────────────────────────────┘
                                   │
                                   ▼  both call
                        entrypoint.sh → launch.sh "/ticket-queue <KEY>"
```

The target is chosen by the function's image config, **not by a separate build**
— which is what keeps "move this onto our own hardware" a config change rather
than a rewrite.

## Why serverless at all

Honest trade, stated once so nobody re-litigates it:

| | Serverless (Lambda) | Self-hosted container |
|---|---|---|
| Time ceiling | **hard 15 min, not purchasable** | none |
| Shell tier key | from the secret store, no agent | a file that is always there |
| Writable filesystem | `/tmp` only | normal |
| Failure alarm | log metric filter → alarm → email | the host scheduler's own failure mail |
| Trigger | webhook + scheduled rule | cron only |
| Drift | repo baked; stamped commit | `git pull` per tick |

The ceiling is the one that bites. A multi-item ticket is what exhausts it, and
no amount of budget buys that back — the fix is the wrap-up/partial protocol in
[ARCHITECTURE.md](ARCHITECTURE.md) §6, not a bigger timeout. If you have a host
with no ceiling, route long tickets there and leave the serverless path for the
single-ask traffic it handles well.

## Files

| File | Role |
|---|---|
| `ops/agent/Dockerfile` | one image, both targets. Read its comments — every `ENV` and `RUN` there is a bug that already happened |
| `ops/agent/entrypoint.sh` | freshness, writable checkout, push probe, **credential preflight**, then `launch.sh` |
| `ops/agent/launch.sh` | which harness, model and model server; shared with the benchmark ([BENCHMARK.md](BENCHMARK.md)) |
| `ops/agent/lambda-bootstrap.sh` | ~40 lines of `curl` against the Runtime API, instead of a native runtime client |
| `ops/agent/lambda-run.sh` | the orchestrator: secrets, self-test, pick a ticket, retry guard, budget, outcome |
| `ops/agent/dispatch.py` | the HTTP front door. Validates the shared secret, fires the agent async, returns 202 |
| `ops/agent/claude-settings.json` | the agent's whole permission set: `bin/` by name, writes to `wiki/` only, the guard hook (SECURITY.md) |
| `ops/agent/progress.sh` | the agent's clock and progress log, as one allow-listed tool |
| `ops/agent/retry-guard.py` | counts recent automated stops on a ticket. Fails open |
| `ops/agent/stream-log.py` | turns `stream-json` into one log line per tool call + running token totals |
| `ops/agent/image-smoke.sh` | runs **inside** the built image, before it ships |
| `ops/agent/config.sh` | the only place your names live: function, repo, secret prefix, project keys |

## The dispatcher exists because of a timeout mismatch

An API gateway's integration timeout is typically a hard 30s; the agent runs up
to 900. A direct webhook → agent wiring **cannot work** — and worse, the sender
would time out and **retry**, double-running the ticket. The front door must
answer immediately:

```
webhook → dispatch.py   validate secret + key, invoke async, 202 in ~0.3s
        → agent         one ticket, up to the ceiling
```

Keep the scheduled rule enabled alongside the webhook. Same code path,
negligible cost, and it turns a lost webhook into a 15-minute delay instead of a
ticket nobody ever works.

**Two guards on the webhook, both load-bearing:**

- Validate the shared secret with a **constant-time compare**, and reject
  anything that is not a well-formed issue key *before* it reaches a shell.
- If you trigger on comments, the rule **must** exclude the agent's own
  comments. The agent comments on nearly every run, so without that condition
  you have a feedback loop writing to a live client site.

Rotating the secret means updating **both** sides — the stored value (then
redeploy, so the dispatcher picks it up) and the header in the sender. They are
not linked.

## Freshness

The flow lives in the repo; the image must not be allowed to run a stale copy of
it silently.

- **Mounted-checkout target:** `git pull --ff-only` at entrypoint, and a failed
  pull is a **hard stop**, not a warning.
- **Baked-image target:** there is no pull, so the build stamps
  `AGENT_REPO_SHA` and the runner logs it on every invocation. A skill that has
  drifted from `main` is then visible in the log instead of invisible.

Both targets are **ephemeral per run** (`--rm`, or a fresh sandbox). Long-lived
containers reintroduce exactly the drift the skill header warns about.

## Writable filesystem, and why the agent could not save what it learned

On a serverless target the filesystem is **read-only outside `/tmp`**, and the
baked repo is not a git checkout. So every `Edit`/`Write` failed there no matter
what the settings allowed — and that silently killed the durable-knowledge step
for *every* unattended run. Three separate runs each found something worth
keeping, could not commit it, and posted it to the ticket asking a human to
paste it in. Two were harvested by hand; the pattern does not scale.

> ⚠️ An earlier diagnosis blamed a `PreToolUse` guard for the same symptom. That
> was wrong, and it pointed at the wrong fix — loosening a guard would have
> changed nothing. **Read-only filesystem, not permissions.**

The fix, in `entrypoint.sh`: copy the baked repo into `/tmp`, make it a real git
repo, export `AGENT_REPO_DIR`, and tell the skill to write there.

Two traps that cost real work:

- **Probe push capability; never infer it from a token being present.** A
  read-only token is equally non-empty, so presence-as-capability makes the
  container announce "push available", lets the agent do the work, 403 at the
  push, and report a run that looks like every other one. Ask the API for
  `permissions.push`. **Fail closed** — an unreachable API, a mangled body, a
  revoked token and an under-scoped token all land on "cannot push", which is a
  supported, tested path (commit locally, report the diff on the ticket). A
  false negative costs one note; a false positive costs work the agent believes
  it saved.
- **Re-root on the default branch every run, cold *or* warm.** A baseline commit
  with no parent shares no history with `main`, so every PR from it is rejected
  with "no history in common" — after the push has already succeeded. By the
  time that was found, ~15 orphan branches had stranded their knowledge.
- **Rebuild the working copy and re-probe on every invocation, warm or cold.**
  The working copy was once cached per container with the probe behind the same
  guard, so every warm container (most of them) reported "cannot push",
  indistinguishable from "the agent never started". It is now rebuilt from the
  image every time, which also means a run can't leave anything behind for the
  next one (SECURITY.md).

## Credentials

Fetched from the secret store into the runner's environment on each
invocation, never written to a file the agent could read. Required vs optional is a real distinction: an optional name that is
absent must **degrade** the run, never fail it.

| Kind | Example | Absent means |
|---|---|---|
| required | Jira email + token, platform user + password | the run cannot start |
| optional | shell-tier private key | REST-only; the purge and deep writes escalate |
| optional | a repo write token | the agent commits locally and pastes the diff instead |
| optional | a read-only code-repo token | one sweep reports `unrun`, honestly |

Optional-by-design is what makes a tier hot-swappable: **the image bakes the
secret *name list*, not the values**, so adding, rotating or retiring one needs
no redeploy. Redeploy only when the runner script itself changes.

### Which credential pays

**Subscription token preferred, metered key as the fallback.**

```
CLAUDE_CODE_OAUTH_TOKEN   preferred — `claude setup-token`, no marginal cost
ANTHROPIC_API_KEY         the fallback — metered, never expires
```

> ⛔ **They must never both be exported.** A set `ANTHROPIC_API_KEY` wins, so
> *adding* the subscription token without removing the key keeps billing metered
> while every log line reads like a successful switch — §0's failure mode
> exactly. `entrypoint.sh` unsets the loser, and the test suite asserts it does.

**The choice is a preflight, not a retry.** One trivial model call before the
agent starts. It cannot be a mid-run failover: the skill claims the ticket and
posts client-visible comments, so a second pass could double-post. An expired
token and a spent subscription limit look identical from the probe, and both
mean the same thing, so one branch covers both.

**What you are trading:** the subscription has no marginal cost but its limits
are **shared with your own interactive sessions** — an unattended drain can
spend the allowance and then block the human. The metered key has no shared
ceiling but real per-run cost and never expires.

**Report which one paid, in the result.** Platform log lines carry duration,
billed duration and memory — **never tokens or billing** — so a cheap run and an
expensive one are indistinguishable. Without `"auth"` in the result, a fallback
that has quietly become permanent runs forever.

Store the token with a script, not a hand-rolled parameter write. It is the
renewal path too, and it closes three traps that all fail quietly: a copied
token carries a **trailing newline** and the auth header then fails for a reason
nothing reports; a **stale clipboard** stores the wrong value and the preflight
just falls back, indistinguishable from a normal run; a **warm container** keeps
the cached credential set, so a correctly-stored token looks inert until you
retire warm containers. End by running the self-test and exit non-zero unless
the result reads `"auth": "subscription"` — "stored" is not proof.

## Observability

Three things have to reach the result object, because nothing else reports them:

```json
{"status":"ok","ticket":"DESK-123","auth":"subscription","can_push":"1",
 "usage":{"turns":14,"input":…,"cache_read":…,"output":…,"cost_usd":…},
 "detail":"completed"}
```

- `auth` — which credential paid (`local` = your own model server). Set in **one** place, so no exit path omits it.
- `can_push` — the *probed* capability, not the token's presence.
- `usage` — written turn by turn to a file, so **a killed run still reports what
  it spent** (`"complete": false`). Embedded as an object, not a string, so a log
  query can read `usage.cache_read` directly.

The agent runs in `stream-json` piped through `stream-log.py`, which emits one
line per tool call. Default text output printed nothing until the agent
finished, so a run killed at the ceiling left an **empty log** — on one ticket,
13.75 minutes of completely invisible work. Note the pipe: the exit code that
matters is the agent's (`PIPESTATUS[0]`), never the logger's.

**Baseline worth knowing:** a two-turn trivial `claude -p` run measures ~40K
tokens of harness context before reading any repo file. The dispatcher, skill
and wiki add ~20K more. That is the floor every cold start and every resume pays
again — which is the real argument for keeping `CLAUDE.md` short.

## The self-test

`{"selftest": true}` runs the preflight and **nothing else**: no ticket claimed,
nothing written. It is the only way to prove, *from inside the runtime*, that:

- the secret store is reachable and the names resolve;
- REST answers (`200`, and the helper actually reached the network);
- Jira is **visible** — not merely `200`. Assert a **non-zero count** against a
  query that must never be empty; a mis-scoped search returns `200` with an
  empty list, which is indistinguishable from an idle queue;
- egress on the shell tier's port reaches the platform — a key fetched from the
  store says nothing about whether the sandbox can connect;
- the model credential works, through the **real** selection code.

Three verdicts, and the distinction is what makes auto-rollback safe:

| Verdict | Meaning | CI does |
|---|---|---|
| `ok` | everything green | keep |
| `degraded` | the code runs, an **external** dependency is down | **keep** and warn — the old image would hit the same outage |
| anything else | this image's fault | **roll back** and fail |

That distinction was learned the hard way: a helper bug made every script exit
silently, the REST probe read as empty, and the old verdict logic still said
`ok`. Hence: no HTTP status at all means *our* script died before the network —
report `error`. A real non-200 is the site's problem — that stays `degraded`.

When you capture the preflight's output, **surface every line**, don't pipe
straight into a `grep` for the one you want. Doing that hid three separate
things in one day: the push probe's verdict, the token-expiry countdown, and the
warning that fires when expiry is near. The self-test is the natural health
check, so a warning that only ever appears there is a warning nobody receives.

## CI auto-deploy

**Every merge to the protected branch that touches anything baked into the image
deploys it.** That includes `docs/` and `wiki/` — the agent reads them at
runtime, so a wiki merge *is* a behaviour change for it.

```
build → smoke-test INSIDE the image → push → update function code
  → self-test → ok: done │ degraded: keep + warn │ else: ROLL BACK + fail
```

Before this, a merge changed nothing until someone ran the deploy script from a
laptop: **merged-but-never-shipped by default**, and the running agent drifts
further from `main` with every merge.

| | |
|---|---|
| **Auth** | OIDC → a role scoped to this repo's deploy environment, on the protected branch only. **No stored cloud keys.** PRs, forks and branches cannot assume it |
| **Can do** | push to one image repo; get, update and invoke one function |
| **Cannot do** | IAM, schedules, alarms, the secret store, the dispatcher, any other function. Those stay with the human-run script. **CI never enables or disables a schedule** |
| **Gate** | the merge itself. For a second gate, add a required reviewer on the deploy environment |

That split is the point: CI swaps *code*. Turning the agent loose on a live site
— enabling a schedule — stays a deliberate human act.

**Rollback.** Automatic on a failed self-test (previous image restored, run goes
red, the bad image stays for debugging). By hand: re-run the workflow with
`rollback_to` = an earlier short SHA; every deploy is tagged with one, so there
is no rebuild. Without CI at all: one `update-function-code` call with the old
image URI.

**Architecture matters and nothing warns you.** A plain build on an arm64 laptop
produces an image that dies with `exec format error` on an x86_64 host. Check
the target's `uname -m` first, and verify what actually landed
(`docker image inspect --format '{{.Architecture}}'`) rather than assuming.

## Still open, wherever you stand this up

> **TIER-2 throughout this file.** The runner's shape is conventional; where it
> is behind the state of the art — a deny-list where a policy engine belongs,
> a progress log where durable execution belongs — is set out in
> [PRIOR-ART.md](PRIOR-ART.md) §4. The one load-bearing part is the runner,
> not the agent, classifying the outcome (§3 there).

These are honest gaps, not omissions:

- **Token renewal has no automation.** The subscription token expires; when it
  does the runner falls back to the metered key and keeps working, which is the
  point and also completely silent. Give it three signals — `auth` in the
  result, a warning line in the log, and an alarm on a metric filter — and put
  the renewal on a calendar.
- ⚠️ **An alarm with no confirmed subscription is deaf.** Re-send the
  notification opt-in on every deploy and print whether it is confirmed. An
  alarm that goes red and tells nobody is worse than no alarm, because it reads
  as coverage.
- **Pushing what it learned needs a git identity on the runner** — a deploy key
  or token — and the protected branch means the agent can only ever open a PR.
  Until that identity exists, durable knowledge dies with the tick.
