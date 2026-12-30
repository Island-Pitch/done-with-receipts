# Setup — zero to a running agent

> Done this before? [FORK-A-CLIENT.md](FORK-A-CLIENT.md) is the same twelve
> steps as a tick-list, with the per-client values in one table.

In order. The ordering is the content: **every step before step 9 writes
nothing to a live client site**, and the last thing you turn on is the schedule.

> The single rule for this whole document: **do not enable a trigger until you
> have watched one real ticket go end to end.** Neither runner in the original
> implementation had completed a real run when its cron was first considered, and
> the first thing a premature schedule does is write to a live client site on a
> flow nobody has observed.

## 1. Copy the template, fill the holes

```bash
gh repo create <org>/client-<name> --private --clone
# copy this repo's contents in, then:
grep -rn '<[A-Z_]*>' CLAUDE.md docs/ ops/ .claude/ .github/
```

Every `<ANGLE_BRACKET>` is a decision you have to make. Work through
`CLAUDE.md` first — it is the file loaded into every session, and it is the one
that defines the gate.

Then set the names once, in `ops/agent/config.sh`:

```bash
AGENT_NAME=ticket-agent          # function / container / image name
DESK_PROJECT=DESK                # the JSM project key
DELIVERY_PROJECT=DELIV           # the Jira Software project key
SECRET_PREFIX=/client/ip-bot     # secret-store path prefix
AGENT_GITHUB_REPO=org/repo       # this repo
```

Nothing else should contain a client name. `make check-whitelabel` greps for the
ones that matter.

## 1b. Lock the branch server-side, before anything can push to it

Do this now, not at step 10. It is two commands, and it is the only control in
the whole system that the agent cannot edit its way past.

```bash
gh api -X POST repos/<org>/<repo>/rulesets --input - <<'JSON'
{"name":"main","target":"branch","enforcement":"active",
 "conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":[]}},
 "rules":[{"type":"deletion"},{"type":"non_fast_forward"},
          {"type":"pull_request","parameters":{
             "required_approving_review_count":0,
             "dismiss_stale_reviews_on_push":true,
             "require_code_owner_review":true,
             "require_last_push_approval":true,
             "required_review_thread_resolution":false,
             "allowed_merge_methods":["merge","squash"]}}]}
JSON
```

`require_code_owner_review` is what makes this a gate rather than a speed bump:
with a review count of 0 and no code owners, anyone with write access, the
agent's token included, can merge their own PR. It needs the `CODEOWNERS` file
in *The two lanes* below; until that exists, set the count to 1 instead.
`dismiss_stale_reviews_on_push` and `require_last_push_approval` stop a push
after the approval from riding it in.

### Why this and not the deny list

The gate exists in three independent places, and they are **not** equally
strong. Ranked by what it takes to defeat them:

| Control | Defeated by | Who can defeat it |
|---|---|---|
| the skill's guardrails | ignoring a sentence | the agent, any run |
| `ops/agent/claude-settings.json` deny list | one edit to that file | the agent, if it can push |
| **a server-side branch ruleset** | an org admin changing it on the forge | **not the agent, ever** |

The first two are worth having — they fail fast, in-process, with a readable
error. But a deny list is enforced by the thing it is restraining. A ruleset is
enforced by the forge, which does not run the agent's code, read its settings,
or care what any file says.

Measured on this very repository, in this order:

1. A direct `git push` to `main` was refused — *"Changes must be made through a
   pull request."* So the work became a branch and a PR.
2. `gh pr merge` was then refused by the deny list, **even with the human's
   explicit go-ahead in conversation** — a deny list cannot know about a verbal
   approval, which is a feature, not a bug.
3. Only a human running one command landed it.

Note what the first one did: it turned an attempted push into the correct
workflow rather than into a failure. That is the shape to aim for.

### ⚠️ The repo-level merge settings LIE

`repos/{owner}/{repo}` reports `allow_rebase_merge`, `allow_squash_merge` and
`allow_merge_commit` — and a ruleset's `allowed_merge_methods` silently
overrides all three. The repo flag has no idea the ruleset exists.

This cost two round-trips here: the repo reported `allow_rebase_merge: true`,
`gh pr merge --rebase` was rejected with *"Rebase merges are not allowed on this
repository"*, and only then did the real answer turn up. **Always read the
effective rules:**

```bash
gh api repos/<org>/<repo>/rules/branches/main --jq '.[].type'
gh api repos/<org>/<repo>/rules/branches/main \
  --jq '.[] | select(.type=="pull_request") | .parameters.allowed_merge_methods'
```

Textbook §0 of [ARCHITECTURE.md](ARCHITECTURE.md): a value that reads as
authoritative, where only the attempt tells you it is not. Ask it of every
setting you are about to rely on — *would this tell me if it were wrong?*

A new repository in an org often **inherits** an org-level ruleset, so check
before you create one. Inherited rules show up in the same `rules/branches/main`
output, which is the other reason to prefer it over the repo settings page.

### The two lanes, as automation

The wiki has two write-back lanes — knowledge auto-merges, behaviour gets
reviewed ([WIKI.md](WIKI.md) § *The two write-back lanes*). Wire them here, in
the same sitting as the ruleset, because the two halves only work as a pair: the
fast lane is safe **because** the review gate covers everything it does not.

**One file does the splitting.** `CODEOWNERS` is the only path-aware review
mechanism on the forge — rulesets are branch-scoped and cannot condition on
paths. Own everything that changes behaviour; leave the notes folder unowned
(full version to copy: `docs/templates/CODEOWNERS`):

```
# .github/CODEOWNERS
*                           @<org>/<review-team>
/ops/                       @<org>/<review-team>
/.claude/                   @<org>/<review-team>
/.github/                   @<org>/<review-team>
/scripts/hooks/             @<org>/<review-team>
CLAUDE.md                   @<org>/<review-team>

# Deliberately UNOWNED — this is what makes the fast lane possible.
/wiki/inbox/
```

Then set the ruleset to review **by ownership**, not by count:

```bash
# in the pull_request rule's parameters:
"required_approving_review_count": 0,
"require_code_owner_review": true
```

Those two together give you path-conditional review, which is the thing people
usually assume is impossible: a PR touching only unowned paths needs no
approval and can auto-merge, while a PR touching one line of `ops/` or the skill
cannot merge without an owner. A non-zero `required_approving_review_count`
would break the fast lane, so leave it at 0 and let ownership decide.

| Lane | What it covers | Gate |
|---|---|---|
| **knowledge** | `wiki/inbox/*.md` only | none — auto-merges |
| **behaviour** | `ops/`, `.claude/`, `.github/`, `scripts/hooks/`, `CLAUDE.md`, and every wiki **page** | a code owner approves |

**Turn the auto-merge workflow on:** `.github/workflows/wiki-contrib-automerge.yml`
ships with this repo, **off**. Turn it on with the repository variable
`WIKI_FASTLANE=true` once the review team exists. It never checks out the PR's
code, and it merges only the exact commit it checked. Three locks make it safe,
and all three are load-bearing:

1. **Author guard** — `pull_request_target` runs with write permission in the
   *base* repo's context, so without an `author_association` check anyone able
   to open a PR could land a file. This is the single most dangerous line to
   delete in the whole repo.
2. **Path check** — *every* changed file must match `wiki/inbox/*.md`. This is
   what stops the obvious attack: one note plus one line of `ops/` in the same
   PR, riding the fast lane. A mixed PR falls back to human review and the
   workflow says why.
3. **Frontmatter validation** — a note without `contributed_by`, `date`,
   `confidence` and `source` is a claim nobody can check, and an unverifiable
   claim is what the lane exists to quarantine rather than propagate.

**Add the `workflows` rule** to the ruleset while you are there — it blocks a
merge until the required workflows pass, so a PR cannot land while the leak scan
or `make test` is red. This repo has it:

```bash
gh api repos/<org>/<repo>/rules/branches/main --jq '.[].type'
# deletion  non_fast_forward  pull_request  workflows
```

**Local hooks, for the half CI cannot see.** CI runs after the fact; hooks run
before the edit lands, which is the only point at which a mistake is still free:

| Hook | Does | Why a hook and not CI |
|---|---|---|
| `PreToolUse` → `scripts/hooks/guard-generated-pages.py` | refuses a hand edit to a generated page | the edit would survive until the next sync, then vanish with no diff and no error — CI sees nothing wrong |
| `PreToolUse` → guard the source layer | refuses any mutation of immutable sources | once a source is rewritten, every citation above it is unverifiable |
| `SessionStart` | injects `wiki/hot.md` and the pending inbox count | an agent that does not know a page exists will not read it |
| `Stop` | warns when durable knowledge was learned and not committed | the knowledge is gone the moment the session ends |

They go in `.claude/settings.json`, which is checked in — so the discipline
travels with the repo rather than living on one machine. ⚠️ A hook whose script
is **missing** fails every matching tool call with an error naming the hook and
not the cause; if every `Edit` suddenly fails after you move files, look there
first.

**On automated PR review for behaviour changes:** worth adding, worth being
honest about. An automated reviewer (a review action, or a job that fails when
`ops/` changed without `make test` passing) is *advisory* — it catches the
mechanical half and it never gets bored. It is not the gate. The gate is a code
owner, because the question that matters on a behaviour PR is not "is this
correct" but "should the rule change too" ([HUMAN-FLOW.md](HUMAN-FLOW.md) § *Per
PR the agent opened*), and only a person who knows why the rule exists can
answer that.

## 2. Identity and credentials

One bot identity for all Jira work, with its own Atlassian account and API
token. Use a **separate identity from any human** — the webhook author guard
([ATLASSIAN.md](ATLASSIAN.md) §Automation rules) depends on being able to tell
the bot's comments from everyone else's.

```bash
cp .env.example .env && chmod 600 .env
$EDITOR .env
```

Then prove each credential, which is what step 3 does for you.

For the Claude credential, prefer the subscription token:

```bash
claude setup-token      # paste the sk-ant-oat… into .env
```

Confirm the variable name against what the command actually prints.

## 3. Prove the channels locally

```bash
make preflight            # human-readable
make preflight-json       # machine verdict
```

Exit 0 means Jira is live and you may proceed. **Exit 1 means stop** — without
Jira nothing can run or report.

```
jira:     true   (positive control passed)
platform: true   (HTTP 200)
shell:    false  (unavailable — REST covers fields and status, not deep writes)
```

A `false` shell tier is a *supported* state, not a blocker: REST-only runs
escalate the operations that need it. A `false` Jira is a blocker.

If `jira: false` says *"positive control FAILED"*, read it literally — the
credentials are reaching Jira without seeing the project. **Do not trust any
sweep** until that is green; an unauthenticated search returns `200` and an empty
list.

## 4. Derive your taxonomy from the real corpus

Do not write a routing table from what you *expect* the queue to contain.

```bash
bin/tracker recent 3650 | cut -f1 | while read -r k; do bin/tracker get "$k"; done \
  > /tmp/corpus.jsonl
# then: count prefixes, count the unprefixed share, name the families
```

Write the result into `ops/queue/scenarios.yaml` with real counts, real
`last_seen` dates and a real `meta.corpus` size. Expect the unprefixed share to
be 15–20% and **steady** — it is humans writing prose, not a legacy pattern.

```bash
ops/queue/triage.py --selftest
ops/queue/triage.py --summary "[Some Prefix] a real ticket title"
```

Mark the money and uptime families `never_autonomous: true`. That flag outranks
every prefix.

## 5. Write the work-pipeline skill

This is the part no template can give you. [SKILLS.md](SKILLS.md) §What the
work-pipeline skill must guarantee is the checklist; the invariants there are
what make an unattended run safe.

Run it **interactively, on real tickets, for a while** before automating
anything. The queue skill's triage and the pipeline's non-negotiables both get
sharper with each ticket, and you want that learning in the file before a cron
is executing it.

## 6. Bootstrap the wiki

```bash
make wiki-verify
```

Start with `wiki/index.md`, `wiki/org/overview.md` and `wiki/tech/
environments.md`. Add categories when you have knowledge for them.

Register the hooks in `.claude/settings.json` ([WIKI.md](WIKI.md) §Hooks) — and
make sure every hook script is **also** present wherever the agent runs, or
every `Edit` and `Write` fails silently.

## 7. Build the image and smoke-test it

**Check the target architecture first.** It is the failure nothing warns you
about:

```bash
ssh <host> 'uname -m'      # x86_64 → buildx --platform linux/amd64
                           # aarch64 → build natively, or --platform linux/arm64
```

```bash
make agent-build                 # build from the repo root, not ops/agent/
make agent-smoke                 # runs image-smoke.sh INSIDE the built image
docker image inspect <image> --format '{{.Architecture}}'   # verify, don't assume
```

The smoke test checks the image that will actually ship, not the checkout it was
built from: the CLI runs, Python has its modules, the platform CLI works, `jq`,
`git`, `curl`, `ssh`, `gh` and `openssl` are on `PATH`, and the repo stamp
matches. CI refuses to push on any failure.

## 8. Credentials in the secret store, and the self-test

Put the required and optional names in the store under `$SECRET_PREFIX`
([RUNNER.md](RUNNER.md) §Credentials). The image bakes the **name list**, not the
values, so rotating one later needs no redeploy.

```bash
./ops/agent/store-claude-token.sh    # clipboard → store → retire warm → verify
```

### The GitHub login: one per client

**Never reuse another client's GitHub token.** One token across two clients
means a bad ticket at one can reach the other's code.

```bash
make github-login    # an organization owner clicks Create, then Install
```

It creates a GitHub App for this agent, stores its key under
`$SECRET_PREFIX/github/`, and checks that it reaches `AGENT_GITHUB_REPO`, the
submodules you list (below), and nothing else. On the Install page choose **Only select repositories**.
`make agent-deploy` runs the same step, so it can't be skipped. GitHub has no way
to do the two clicks from a script.

Every run makes a one-hour token from it and repeats the check. If someone later
widens the app, the agent stops pushing and says why. The app has no `workflows`
permission, so GitHub refuses any push that edits `.github/workflows`.

#### Submodules: where the agent may propose code

The agent always proposes wiki changes in `AGENT_GITHUB_REPO`. To let it propose
fixes in the project's submodules too, list each one in `ops/agent/code-repos.json`:

```json
[{"name": "app", "repo": "org/app", "base": "main", "may_change": "src/.+\\.(tsx?|css)", "draft": false}]
```

One login covers the wiki and every submodule listed, and nothing else. Leave out
submodules shared with other clients. When you add one later, first add it to the
app on GitHub (**Repository access**), then merge the change to this file: until the
two match, the agent has no GitHub access and says why.

**Check what a pull request sets off in each repository first.** If its build runs
with cloud access, keep every file that build executes out of `may_change`. If
some pull requests there merge by themselves, set `"draft": true`.

Then the one call that proves the whole stack from inside the runtime, without
touching a ticket:

```bash
make agent-selftest     # {"selftest": true}
```

Read the verdict, not just the exit code:

| Verdict | Means |
|---|---|
| `ok` | credentials, REST, Jira **visibility**, shell egress and the model credential all green |
| `degraded` | the code runs; an external dependency is down. Note *which* |
| `error` | this image's fault. Fix before going further |

Check `"auth"` in the result. If it reads `metered-api-key` when you expected
`subscription`, the token is expired, rate-limited, stored with a trailing
newline, or shadowed by a warm container — **not** "working fine".

## 9. Deploy the infrastructure — by hand, once

A human runs this, not CI. It creates the function, the role, the schedules
(**disabled**), the alarm and the dispatcher.

```bash
./ops/agent/deploy-lambda.sh --dry-run    # shows every change, makes none
./ops/agent/deploy-lambda.sh
```

Two things to get right here:

- **Reserved concurrency 1.** One run at a time. Two concurrent runs can
  double-post a client-visible comment, which is the worst thing this system can
  do.
- **Confirm the alarm's notification opt-in.** An alarm with an unconfirmed
  subscription goes red and tells nobody, which reads as coverage. The script
  re-sends it and prints whether it is confirmed.

## 10. Wire CI auto-deploy

```bash
./ops/agent/setup-ci-deploy.sh --dry-run
./ops/agent/setup-ci-deploy.sh      # OIDC provider, role, policy, environment, variable
```

Idempotent — re-run it to repair drift. It should refuse the wrong cloud account
and refuse a custom OIDC subject template (which would produce a role nothing
can assume).

After this, a merge to the protected branch rebuilds and redeploys the agent,
self-tests it, and rolls back on failure. The merge **is** the approval gate.
CI can swap code and nothing else — in particular it never enables or disables a
schedule.

## 11. One real ticket, watched

```bash
make agent-run TICKET=DESK-123      # or: aws lambda invoke … '{"ticket":"DESK-123"}'
```

Watch the log. Then check all three surfaces by hand — Jira comments, the
platform, and the repo — and confirm the result object:

```json
{"status":"ok","ticket":"DESK-123","auth":"subscription","can_push":"1",
 "usage":{…},"detail":"completed"}
```

`status: ok` with an empty `auth` means the agent never started. A `partial` is
a success with a remainder. A `timeout` should have left the ticket claimable
and a progress log on the ticket.

## 12. Only now, the triggers

```bash
# the scheduled sweep (belt and braces — turns a lost webhook into a delay)
aws events enable-rule --name <agent>-tick
# and toggle the automation rule on in the Jira project
```

Enable **one** path first and let it run for a few days. A webhook does not
replace a poll, it races it ([ATLASSIAN.md](ATLASSIAN.md) §Automation rules), and
the concurrency limit — not the design — is what stops them double-posting.
Decide which is primary before enabling both.

Schedule the queue-wide sweeps **separately and less often** than the ticket
tick: they are read-mostly, they re-cover the same ground, and most of what they
catch moves on the order of days. Daily is enough. A 15-minute sweep cadence
burns budget for nothing.

## The ongoing chores nobody automates

- **Renew the subscription token.** Calendar it. Expiry is silent; the agent
  falls back to the metered key and keeps working.
- **Rotate the API token and the app password.** The client's GitHub App has
  nothing that expires. An older install on a shared or fine-grained token
  should move to `make github-login`. Until then, that token expires at a known
  date, and the API reports it on every authenticated response — warn from 30
  days out rather than keeping a reminder elsewhere.
- **Re-derive the taxonomy** after any upstream filer change.
- **Run `/wiki-triage`** weekly, or the inbox becomes the transcript the wiki
  exists not to be.
- **Rotate and delete `.env`** if the machine is ever shared or cloud-backed. A
  NAS is shared by definition and often cloud-synced; that is a deliberate
  decision, not a default.
