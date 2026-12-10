# Fork a client

The checklist. [SETUP.md](SETUP.md) is the same work with the reasoning attached
— read that the first time, use this one on every engagement after.

Tick these in order. The order matters: steps 1–4 cost an hour and are reversible,
steps 5–8 cost a day, and step 9 is the one that can wake a client at 3am.

---

## 1. Copy, don't submodule

```bash
gh repo create <org>/client-<name> --private --clone
cd client-<name>
# copy this repo's contents in, then commit
```

**Put the branch ruleset on before you do anything else** — see
[SETUP.md](SETUP.md) §1b. It is the only part of the gate the agent cannot edit
its way past, and a new repo in an org may already inherit one, which changes
which merge methods work.

A fork or submodule sounds tidier and is worse: every client diverges within a
month — different statuses, a different platform tier, a different taxonomy —
and you will spend more time reconciling the shared history than you ever saved.
Copy it, then let it drift on purpose.

Before the first commit, delete what does not apply: the platform adapter if
this client's platform is nothing like REST, the shell tier if there is none,
`wiki-sync` if you have no generated pages. Dead scaffolding is read as a
promise by the next agent.

## 2. The values — all of them in two files

Everything client-specific lives in `ops/agent/config.sh` and `.env`. If
`make check-whitelabel` finds a client name anywhere else, that is the bug.

`ops/agent/config.sh`:

| Set | To | Gotcha |
|---|---|---|
| `AGENT_NAME` | function / image / container name | also the log group name |
| `BOT_DISPLAY_NAME` | the name on the agent's git commits | cosmetic. The runner identifies the bot by the **accountId** of the Jira credentials (`/rest/api/3/myself`), never by display name, which anyone can copy |
| `DESK_PROJECT` · `DELIVERY_PROJECT` | the JSM key · the Software key | never the same project |
| `CLAIMABLE_STATUSES` | statuses the picker may claim | **include the handed-back status.** Omitting it is invisible: the run reports an empty queue and exits 0 |
| `HOLDING_STATUS` | where an escalation parks | must be reachable from in-progress in *every* request type's workflow |
| `AWS_REGION` · `SECRET_PREFIX` · `ECR_REPO` | your cloud names | `SECRET_PREFIX` is the only thing tying the image to a client's secrets |
| `AGENT_IMAGE_ARCH` | the function's architecture | a Mac builds `arm64`; a mismatch dies at INIT saying only "Runtime exited" |
| `AGENT_GITHUB_REPO` · `GITHUB_ORG` · `GITHUB_REVIEW_TEAM` | this new repo | leave blank to disable the agent's own PRs |
| `SHELL_TIER_HOST` | the shell host, or **empty** | empty is a supported configuration, not a gap — the agent runs REST-only and says so |
| `PLATFORM_PROBE_PATH` | a cheap authenticated endpoint | must 200 only when auth works. A path that 200s anonymously makes the preflight useless |

`.env` (chmod 600, never committed) — copy `.env.example` and fill it. Keep the
variable **names** identical to the secret-store parameter names in
`ops/agent/lambda-run.sh`, or the local and unattended paths diverge silently.

## 3. Add the client's strings to the leak scan

Put them in a **gitignored** `.whitelabel-deny` at the repo root — one regex
per line, `#` comment lines allowed. Never in `scripts/check-whitelabel.sh`: a
committed list of the client's people, hostnames and ticket prefixes is itself
the leak it was written to prevent.

```
# client / brand name, and the production hostname
acme
acme\.com
# install or environment names
acmestaging
# the ticket prefix
\bACME-[0-9]
# people who appear in tickets
firstname|surname
```

Comments go on their own line. A trailing `# …` becomes part of the regex and
the pattern silently stops matching.

**Prove the scan can fail before you trust it passing.** With no deny list it
passes on everything, and a check that cannot fail is not evidence. Plant one
deny-listed string in a scratch file, confirm `make check-whitelabel` fails,
delete the file.

**Re-run it after every new file, not once.** A clean scan is a snapshot. The
first draft of this page shipped two real client first names in the example
above, written *after* the scan that came back clean — and the scan could not
have seen them anyway, because its list was empty.

## 4. Prove the channels before writing any procedure

```bash
make preflight      # every tier, with positive controls
make test           # triage self-test + wiki structure + leak scan
```

`preflight` must report a **non-zero** issue count for the desk project. A clean
`200` with an empty list means the credentials reach Jira without *seeing* the
project, and every sweep built on top of that will report "nothing to do"
forever. This is the single most expensive failure in the whole system; it is
also four seconds to rule out.

## 5. Derive the taxonomy from the real corpus

```bash
bin/tracker recent 3650 | cut -f1 | while read -r k; do bin/tracker get "$k"; done > /tmp/corpus.jsonl
```

Count the prefixes, count the **unprefixed share**, then write
`ops/queue/scenarios.yaml` from what is actually there — not from what the
upstream filer is documented to emit. Delete the example families; they are a
shape, not a starting point.

Mark anything involving money, access or an outage `never_autonomous: true`
before you look at anything else.

## 6. Write the work-pipeline skill

The part no framework can give you: what a ticket actually *does* to the
platform. [SKILLS.md](SKILLS.md) states the invariants it has to guarantee —
claim before work, count the asks, find records on stable data, re-read every
write, draft never publish, log each completed step.

`.claude/skills/ticket-queue/SKILL.md` calls it. Keep the queue skill generic
and the domain in its own file, so the two can be reviewed by different people.

## 7. Bootstrap the wiki

Write `wiki/org/people.md` first — who decides, who answers, how fast, and who
is *not* reachable on a ticket. It prevents more wasted days than any other
page, because a reply posted where nobody reads it looks identical to a reply
that landed.

Add every page you create to `wiki/index.md` as you go. `make wiki-verify`
fails on drift; an agent reads the index first and stops there, so a page
missing from it does not exist.

## 7b. Turn the wiki's rules into checks

A wiki page that says "the series page always carries the next date's artwork"
is knowledge. It becomes behaviour only when a tool acts on it. Run the
`build-checks` skill (`.claude/skills/build-checks/SKILL.md`) once the wiki has
its first pages: it reads the wiki, the incident log and the completed tickets,
and writes the client's lookups, starting with the scope hook
`ops/queue/scope`. Those feed the four checks every run goes through: ask
first, finish first, tell them first, say it plainly ([CHECKS.md](CHECKS.md)).

Do this before the first watched ticket, and again after every incident. A
lesson that only reaches the wiki is a sentence, and sentences are the part
agents drop.

## 8. Image, secrets, self-test — in that order

```bash
make agent-build && make agent-smoke     # local, free, no credentials
ops/agent/store-claude-token.sh          # subscription token → secret store
# ... store the rest of the secrets (SETUP.md §8)
ops/agent/setup-ci-deploy.sh             # OIDC role; no stored cloud keys
make agent-deploy                        # builds, pushes, deploys, self-tests
make agent-selftest                      # expect status=ok, auth=subscription
```

A `degraded` verdict is fine and informative — a tier is down but the image is
sound. `error` means the image cannot reach the platform at all; it rolls itself
back.

## 9. One real ticket, watched. Then the triggers.

**Do not enable a trigger until you have watched one real ticket go end to end.**

```bash
make agent-run TICKET=<KEY>     # one ticket, by hand, while you read the log
```

Read the whole log, not the result line. Check the ticket by hand afterwards:
the comment visibility, the status, the actual change on the platform. Then and
only then turn on the webhook, the scheduled tick and the sweep.

CI auto-deploy is gated on the `AWS_DEPLOY_ROLE_ARN` repository variable
existing, so `deploy-agent-lambda` stays dormant until step 8 — a fresh fork
will not fail a workflow on its first commit.

---

## What usually bites on a new client

| Symptom | Almost always |
|---|---|
| "queue empty" forever | tickets not assigned to the bot's own Jira account, a missing claimable status, or credentials that cannot see the project |
| comments land where nobody sees them | the ticket has no participants — see [ATLASSIAN.md](ATLASSIAN.md) §Participants |
| transition "not legal" | per-request-type workflows. Resolve by name and report the legal set; never fire another id |
| the change is live but invisible | you are REST-only and cannot purge. Say so in the summary |
| function dies at INIT, no message | architecture mismatch, or a missing CLI in the image. `make agent-smoke` answers both |
| the agent re-does finished work | the progress log is empty — it is not logging each completed write |
