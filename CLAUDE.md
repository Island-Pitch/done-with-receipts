# CLAUDE.md

Guidance for Claude Code working in this repository.

> **This file is the template for a client engagement's dispatcher.** It is the
> one file loaded into *every* session, so it holds only what every session
> needs: gates, channels, environments, known issues. Everything else lives one
> layer down and is read on demand.
>
> Replace every `<ANGLE_BRACKET>` placeholder. Delete the sections that do not
> apply. Do **not** grow this file with knowledge that belongs in the wiki — that
> is the single most common way this pattern rots.
>
> **Working on the framework repo itself?** The placeholders are intentional and
> there is no desk, platform or client to reach. The only check that applies is
> `make test`; see `CONTRIBUTING.md`.

## Project overview

**`<REPO_NAME>`** is a **meta-repo** for the `<CLIENT>` engagement.

**This repo does not contain application code.** It orchestrates the codebases
(git submodules), and houses planning artifacts, knowledge and operational
tooling.

Route by task: **code** → `<CODE_SUBMODULE>/CLAUDE.md`. **Standards/governance**
→ `<STANDARDS_SUBMODULE>/CLAUDE.md`. **Orchestration** (environments, tooling,
deployment, ops) → this file.

## Knowledge map — this repo is the LLM wiki

Read top-down; stop at the layer that answers your question.

| Layer | Where | When you read it |
|-------|-------|------------------|
| **1. Dispatcher** | this file, auto-loaded | Always — gates, channels, environments, known issues |
| **2. Wiki** | **`wiki/index.md` FIRST**, then the page it names | Any knowledge question — who/what/why-is-it-like-this |
| **3. Procedures** | `.claude/skills/*/SKILL.md` | The task matches a skill trigger |
| **4. Runbooks + data** | `docs/`, `ops/` | A procedure or wiki page points you deeper |

**Start every session by reading `wiki/index.md`.** Conventions and layer
ownership: `wiki/SCHEMA.md`. Full pattern: `docs/WIKI.md`.

**Anti-scatter rule.** When you learn something durable, write it into the repo
layer that owns it and **commit + push**. Never leave it only in `~/.claude`
memory — that is per-machine, unshared, and invisible to the unattended runner,
which starts from a fresh checkout every time. *Who/what/where/policy* → this
file; *how to do a task* → the skill; *mechanics and edge cases* → `docs/` or
`ops/`; *everything else* → the wiki, logged in `wiki/log.md`. The unattended
agent writes only `wiki/`: a change it wants elsewhere goes in `wiki/inbox/`
for a person to promote.

## The tracker — the desk and the delivery board

Every ticket read and write goes through **`tracker`** (`bin/tracker`), never a
tracker's API directly. Jira Service Management is the adapter we ship; the
contract any other system can implement is `ops/tracker/CONTRACT.md`.

| Project | Use |
|---|---|
| **`<DESK_PROJECT>`** | Client-shared service desk. The client files here; the agent works and answers here. |
| **`<DELIVERY_PROJECT>`** | ALL engineering work: code, PRs, pipeline and agent changes. |

⛔ **Never attach code work to a desk ticket.** When a desk request needs a code
change, `tracker escalate` it to the delivery project and put the **delivery**
key in the branch name and PR title — the forge integration scans
branch/commit/PR-title, never the PR body. Jira specifics: `docs/ATLASSIAN.md`.

- **Visibility is never a default.** `tracker comment KEY internal` or
  `tracker comment KEY public`, body on stdin in a quoted heredoc. A public
  comment must pass the crew-voice gate or `tracker` refuses it.
- ⚠️ **Check participants before relying on a public comment to deliver.** A
  ticket forwarded by a colleague has no participants at all, so a public reply
  reaches nobody — silently, and it looks identical to a delivered one.

## Deployment gate

> ⛔ **The agent must never merge a PR or otherwise land code on a live
> environment without `<APPROVER>`'s explicit approval.** Autonomous work stops
> at a pull request — no merge (any flags), no pushes to protected branches,
> no `make deploy-*`.
>
> Content operations (posts, records, publish/unpublish/draft, tickets) are **NOT**
> gated — only code reaching a live environment is.

This is enforced, not merely documented: unattended, the agent's only git is
`knowledge`, which pushes to a new `agent/*` branch and opens a PR, and a branch
ruleset requiring code-owner review on the protected branch is the backstop.
See SECURITY.md.

## Autonomous channel order

**Assume NO human operator is present** when waking up on a desk ticket. Work
the `.env`-powered channels in this order and never block on an interactive
credential store:

1. **REST** — `platform-api METHOD PATH` (a write's body on stdin). Covers most content work.
2. **Shell tier** — for what REST cannot touch. Autonomous only if the key is on
   disk; otherwise it is operator-present.
3. **CI** — code via branch → PR **and stop there** (see the gate above).
4. **Tracker** — `tracker comment`, `tracker transition`, `tracker assign`.

If every usable channel for a required write is down: **stop, internal-comment
the ticket with exactly what is blocked, assign `<APPROVER>`, transition to
`<HOLDING_STATUS>`.** Do not retry the credential store, do not reach for a
browser.

## Credential source order: `.env` first

Routine credentials live in a **gitignored repo-root `.env`** (perms 0600). Every
helper reads `.env` first and falls back to an interactive credential store only
if a variable is missing — treat that fallback as **operator-present only**. If a
`.env` credential is stale (e.g. REST 401), flag it on the ticket for rotation;
do not hunt for it unattended. Start from `.env.example`.

## Environments

| Environment | Host / install | URL | Alias |
|---|---|---|---|
| Local | `<LOCAL>` | `<LOCAL_URL>` | `<LOCAL_ALIAS>` |
| Dev | `<DEV>` | `<DEV_URL>` | `<DEV_ALIAS>` |
| Production | `<PROD>` | `<PROD_URL>` | `<PROD_ALIAS>` |

## Caches that hide changes

> **End every session of edits with the site-wide purge.** A per-record save
> purges only that record's own URL, so indexes and archives stay stale. The
> purge **verifies itself** — a half-purged cache looks exactly like a purged one.

List each cache layer here, with how to bust it and how to *prove* it was busted.
Runs that cannot purge (REST-only) must say so in the summary rather than imply
the change is fully visible.

## Known issues

Keep a running list. Each entry: the symptom, the root cause, the workaround,
and **how to tell it is happening** — the last part is what saves the next
session, and the part most often left out.

<!--
Template:
- **<symptom>** (found YYYY-MM-DD): <root cause>. Workaround: <command>.
  Health check: <the one command whose output distinguishes broken from fine>.
-->
