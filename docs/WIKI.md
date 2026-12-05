# The LLM wiki

A repo-resident, LLM-written memory. The agent reads it at the start of every
session and writes back what it learned, through a PR lane.

The reason it is a repo and not a memory store: **an agent's private memory is
per-machine, unshared, and invisible to the unattended runner**, which starts
from a fresh checkout every time. A rule that lives only in someone's local
memory is a rule that gets lost — that is exactly how one record-matching
rule disappeared and had to be re-derived from a missed ticket.

## Three layers

```
sources  ──►  wiki/  ──►  outputs/
(raw,        (LLM-written,  (generated artefacts
 immutable)   interlinked)   worth keeping)
```

- **Sources** — raw and immutable. `inputs/`, `docs/`, `ops/`, the submodules,
  the Jira project, anything dropped in. **Read them; never rewrite them as wiki
  maintenance.** A `PreToolUse` hook enforces immutability: existing files in
  `inputs/` are never edited, new ones may be added.
- **`wiki/`** — synthesized documents, not a data dump and not an entity
  registry. Pages read like well-written internal documentation.
- **`outputs/`** — analyses, exports, decks. Date-prefixed.

**The LLM writes and maintains all wiki content.** The human curates sources,
asks questions, and directs the analysis.

## Layer ownership — the anti-duplication rule

This is the part that decides whether the wiki stays useful or becomes a second,
contradictory copy of the repo.

| Knowledge kind | Owner |
|---|---|
| Hard gates, channel order, credentials, environment tables | `CLAUDE.md` — auto-loaded every session |
| Step-by-step procedures | `.claude/skills/*/SKILL.md`, `docs/` |
| Structured domain data | its YAML source, rendered into the wiki as a **generated** page |
| Who/what/why synthesis, project state, history, people, contradictions | **the wiki** |

> If a truth already lives in `CLAUDE.md`, a skill, or a runbook, **the wiki page
> links to it rather than restating it.**

## Layout

```
wiki/
├── SCHEMA.md     operating conventions
├── index.md      master catalog — READ THIS FIRST
├── hot.md        live state, injected at session start, <500 words
├── log.md        append-only operation log
├── inbox/        unverified contributions awaiting triage
├── org/          who the client is — overview, people, brand voice
├── projects/     one page per active workstream
├── ops/          how the engagement runs — playbooks, incidents, generated data
└── tech/         the stack — environments, repos, integrations
```

Add categories when you have the knowledge for them, not before. An empty
`sales/` page is noise with a table of contents.

## Conventions that have been got wrong

- **Wikilinks are root-relative from `wiki/`**: `[[org/people]]`, not
  `[[people]]`. Bare sibling forms resolve to nothing and have been found broken
  in practice.
- **Frontmatter `updated: YYYY-MM-DD`** on hand-maintained pages. Load-bearing
  claims carry their source — a repo path, a ticket key, a PR, a dated message.
- **Flag contradictions inline, never silently pick a side:**
  `⚠️ CONTRADICTS <page>` with both claims and both dates.
- **Current-state claims go stale fast** (ticket status, deploy state). Mark them
  and verify against the live system rather than trusting the page.
- **Generated pages are overwritten.** A hook blocks hand edits and names the
  YAML source and the sync command. Do this with a hook, not a comment: the
  edit's loss is silent, and the next agent has no way to know.

## Operations

Six skills, wired as the only way knowledge moves:

| Command | Does |
|---|---|
| `/wiki-ingest <source>` | read a source fully → **integrate, don't append** → update the index → append to the log |
| `/wiki-query <question>` | read the index first, then the pages; synthesize with citations; surface ⚠️ flags; file durable answers back |
| `/wiki-lint [scope]` | index↔disk drift, contradictions, stale claims, orphans, broken links, log hygiene, generated-page purity |
| `/wiki-contribute` | drop **one** attributed note in `wiki/inbox/` — fast, no review gate |
| `/wiki-triage` | curator pass: promote inbox notes into canonical pages, merge duplicates, or reject with a reason |
| `/wiki-close` | rewrite `hot.md`, append the session's log entries |

"Integrate, don't append" is the whole discipline. A wiki that grows by
appending becomes a transcript, and a transcript is not memory.

## Hooks make the discipline automatic

| Hook | Does |
|---|---|
| `SessionStart` | inject `hot.md` + the index pointer, so every session starts from current state |
| `PreToolUse` on `Write\|Edit\|Bash` | guard source immutability |
| `PreToolUse` on `Edit\|Write` | block hand edits to generated pages — exit 2 with the YAML source named |
| `PostToolUse` | nudge when a session has changed things and written nothing down |
| `Stop` | close-check: did this session leave the wiki consistent? |

A hook whose command file is missing **fails the tool call** — and as far as the
agent's output is concerned, silently. One run could not `Edit` or `Write`
anything and had to report its work as blocked, because a hook script was not
copied into the runner's image. If you register a hook, ship its file everywhere
the agent runs.

## The two write-back lanes

This is the piece that took longest to get right.

| It is… | Write | Branch | Lands |
|---|---|---|---|
| **a plain fact** — who someone is, a preference, a decision, an incident | **ONE new file** `wiki/inbox/YYYY-MM-DD-<author>-<slug>.md`. Touch nothing else | `wiki/contrib-<KEY>-<slug>` | **merges itself** within a minute if the lint is clean; triage folds it in later |
| **a behaviour change** — a skill, a registry, a doc, a script | edit the file | the run's own `agent/…` branch | human review. **Never self-merges** |
| **a behaviour change the agent cannot write** | an inbox note of `kind: correction`, carrying the exact patch and its insertion point | `wiki/contrib-…` | merges as a *proposal*; a curator applies it |

**Why two lanes.** With review on everything, 21 bot PRs sat open because
nothing merged, and the agent kept re-filing what it re-discovered: four PRs for
one crash, two for one fact. More review capacity was not the fix. The fix was a
lane where **a plain fact needs no human**, plus a dedupe step before writing:

```bash
gh pr list --state open --search "<key or 3-4 topic words>" --json number,title
ls wiki/inbox/
```

If one exists, **add your evidence to it** (`gh pr comment`) and stop.

**Build the contribution branch from the default branch, not from the run's own
branch**, so the PR holds only the note. Before this, the lane never fired once:
every durable note was an edit to an existing page on a branch nothing would
auto-merge.

### The auto-merge gate

The workflow refuses anything that is not this exact shape:

- the branch starts `wiki/contrib-`;
- every changed file is **new** and under `wiki/inbox/` (or `inputs/`,
  `outputs/`);
- the lint passes.

The lint *is* the gate. It asks questions as a PR comment and waits for a human
when it is unsure, and re-runs when a team member replies — so an unclear note
becomes a conversation, not a rejection. A draft PR never auto-merges.

### Note format

```yaml
---
type: contribution
kind: learning          # learning | decision | correction | question | source
title: "<one line>"
author: <who>
role: other
date: YYYY-MM-DD
status: proposed
touches: [wiki/org/people.md]
sources: [TICKET-123]
confidence: high
---
```

Body: the claim in 1–3 sentences, then the evidence — exact figures, dates, keys.

Three lint rules worth knowing before you hit them:

- **No `#` comments inside the frontmatter.** The lint reads everything after the
  colon as the value, so `kind: learning  # …` fails "kind must be one of" and
  blocks the merge.
- `sources:` is **required** for `learning`, `decision` and `correction`.
- `touches:` must name pages that **already exist**, and a body under ~40
  characters gets held for a human ("what is the actual claim?").

## Where this runs from matters

On a read-only runner the agent cannot write any of this — see
[RUNNER.md](RUNNER.md) §Writable filesystem. The fallback is to post the intended
note as a ticket comment, naming the target file and the insertion point, for a
human to paste.

**Even unpushable, write the edit first and derive the comment from the diff.**
Do not hand-write prose describing a change you never made: the diff is what
makes it applicable without re-deriving the reasoning. One registry fix was
harvested exactly that way.

But be clear-eyed: **every unattended run loses its durable knowledge unless a
human harvests the comment.** That is why the git identity on the runner is worth
the setup.
