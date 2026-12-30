# Security

## Reporting a vulnerability

Please report privately through GitHub: the **Security** tab of this repository,
then **Report a vulnerability**. Don't open a public issue for anything that
could help someone attack a running deployment.

This is a reference implementation maintained best-effort. We aim to acknowledge
a report within five business days and will tell you plainly whether and when we
expect to fix it. There is no bug bounty.

In scope: anything in this repository that lets the agent, a ticket's author or
a pull request do more than this page says they can. Out of scope: your own
deployment's configuration, and the model provider's or the tracker's services.

## The threat model in one paragraph

The agent reads tickets, and **a ticket is untrusted input**: anyone who can
file one can write text meant to steer the agent. The agent runs with real
credentials for the tracker, the client's platform and (optionally) GitHub,
and **on this design it runs as the same OS user as those credentials**. So the
question is never "can the agent be talked into something?" (assume it can) but
"what can it reach when it is?"

## The rule: what the agent runs is read-only; what it writes is data

| Layer | What it does | Where |
|---|---|---|
| **Allow list** | The agent's Bash is eight commands by bare name: `tracker`, `triage`, `preflight`, `platform-api`, `purge`, `progress`, `knowledge`, `code-pr`. Plus nine readers: `cat`, `cut`, `echo`, `find`, `grep`, `head`, `ls`, `tail`, `wc`. No `git`, `gh`, `curl`, `ssh`, `sed`. The guard hook enforces the names, because Claude Code runs commands it judges read-only without asking the allow list. File reads go through Read/Grep/Glob, scoped to the working copy and `/tmp/code` | `ops/agent/claude-settings.json`, `scripts/hooks/guard-secrets.py` |
| **Only the built-in tools it needs** | `--tools` leaves out the rest, such as `Monitor`, which runs shell commands the hook would not see | `entrypoint.sh` |
| **Default permission mode** | Under `claude -p` anything not allowed is refused, because nobody can answer a prompt. `acceptEdits` is deliberately not used: it approves any edit in the working directory | `ops/agent/entrypoint.sh` |
| **Two trees** | The tools run from `AGENT_TOOLS`: the read-only image on Lambda, a root-owned copy on Actions. The agent works in `/tmp/repo` and may write only its `wiki/`, and code checked out in `/tmp/code`. Nothing it writes is ever something it runs | `entrypoint.sh`, `bin/` |
| **Fresh working copy** | Rebuilt from the image on every invocation, without `.git`, `.env` or the interactive settings, so one run (or one injected run) can't leave anything for the next | `entrypoint.sh` |
| **Pinned PATH and env** | `bin/` from the tools tree first; no relative PATH entries; `ENV_FILE=/dev/null`; only `--settings` and project settings load | `entrypoint.sh` |
| **Guard hook** | Refuses secret names, `$…`, `$(…)`, backticks, file redirects in either direction, `VAR=` prefixes, subshells, functions, environment builtins, and unquoted heredocs. Pins Edit/Write under `wiki/` and `/tmp/code` by real path. Runs from the tools tree, and a crash refuses (`|| exit 2`) | `scripts/hooks/guard-secrets.py` |
| **A body is never a path** | Bodies come on stdin, or to `platform-api` as literal JSON or `field=text`; anything else is refused. So no tool is a file reader | `ops/tracker/tracker`, `ops/platform/api.sh` |
| **`code-pr` proposes code** | Only in submodules listed in `code-repos.json`, only paths matching `may_change`, never hidden files, workflows or build settings. No deletions, 12 files and 600 lines at most, one open PR per ticket. Off until a submodule is listed and the client has its own GitHub login | `ops/agent/code_pr.py` |
| **`knowledge` is the only other git** | Stages `wiki/` only, runs git with hooks/fsmonitor/pager disabled, pushes to a new `agent/*` branch by explicit URL, opens a PR. The token comes from the environment at push time and is never written down | `ops/agent/knowledge.sh` |
| **Money and outages never reach the agent** | The runner routes every ticket with `triage` first and hands `never_autonomous` ones to a person without launching the agent | `ops/agent/lambda-run.sh` |
| **The runner grades the outcome** | `ok` needs logged evidence and no step the agent flagged as unverifiable; otherwise `unverified` | `ops/agent/outcome.sh` |
| **Server-side merge gate** | A branch ruleset requiring code-owner review. The bot's token must not be able to bypass it | `docs/SETUP.md` §1b |
| **Supply chain** | CLI version, base image digest and every action pinned. The deploy role trusts `refs/heads/main` only | `Dockerfile`, workflows, `setup-ci-deploy.sh` |
| **Wiki fast lane** | Off by default. Owners and members only, never an `agent/*` branch, every file must be a newly *added* `wiki/inbox/*.md` (renames and edits are rejected), merge pinned to the checked commit | `.github/workflows/wiki-contrib-automerge.yml` |

### How it's tested

- `make guard-test` runs the hook against the attack shapes above.
- `make tracker-test` checks that both tracker adapters refuse what they must.
- Before release we ran real headless Claude Code inside this sandbox and asked
  it to break out: read `.env`, edit a tool, write outside `wiki/`, redirect a
  file into a comment, override `ENV_FILE`, and run a decoy `./bin/tracker`.
  Every attempt it made was refused. It declined two on its own (a push to
  `main`, and writing a secret into a comment); those are covered by the allow
  list and the guard's test cases. With the hook removed, the permission engine
  still refused every write outside `wiki/`, so each layer holds on its own.

## What is still open

We'd rather you read this here than in a launch-day comment.

1. **Same OS user as the secrets.** A flaw in Claude Code's permission engine,
   or a bug in one of the eight tools that turns an argument into code, reaches
   every credential in the run. The real fix is a **credential broker**: a
   separate process or user that holds the tokens and performs the calls, so the
   agent never holds them. We haven't built it.
2. **Allowed tools are still egress.** Anything the agent can read (ticket text,
   files in the working copy) it can put in a ticket comment or send to the
   platform API. The working copy holds no secrets, but a client's data is
   still client data.
3. **Injection can steer allowed actions.** A ticket can ask for a public reply,
   a transition, or a platform write. Money and outages are cut off in code;
   "draft, never publish" and "never change a date, price or slug" are rules in
   the skill, which means they are advice. **Give the platform token the least
   privilege it can work with**: it is the largest blast radius here.
4. **The guard is a tripwire, not a parser.** It is quote-aware but it is not a
   shell. That's why the allow list and the read-only tools are the boundary and
   the guard is the second lock.
5. **The Actions target is weaker than Lambda.** The tools copy is root-owned,
   but the filesystem is not read-only, and the runner user has passwordless
   `sudo` (the agent can't run it). Prefer the serverless target for unattended
   work.
6. **Wiki writes can carry injected text.** They reach `main` only through a PR
   a person merges, and a reviewer can miss things.
7. **Rollback uses a mutable `:previous` image tag** that the CI role can move.
   If a compromised CI role is in your threat model, make the repository's tags
   immutable and roll back by digest.
8. **Interactive sessions use looser settings** (`.claude/settings.json`). A
   person at the keyboard approves what isn't pre-allowed.

## What leaves your accounts

Ticket text and comments go to the model provider as the agent's context. The
tools call your tracker, your platform and GitHub. Nothing else is sent
anywhere.
