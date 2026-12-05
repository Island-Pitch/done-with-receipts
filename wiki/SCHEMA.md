# Wiki conventions

Three layers. Each owns something the others must not duplicate.

```
SOURCES  (immutable)        raw/ · docs/ · ops/ · the tracker · transcripts
   │                        raw, dated, never edited after the fact
   ▼
WIKI     (LLM-written)      wiki/ — interlinked truths, rewritten freely
   │                        index.md = the catalog, read FIRST
   │                        log.md   = append-only history of operations
   ▼
OUTPUTS  (generated)        outputs/ — artifacts worth keeping, cheap to redo
```

The source layer is **immutable**: existing files are never edited, moved or
deleted, only added to. Everything downstream is a derived reading of them, so a
rewritten source makes every citation above it unverifiable. Worth enforcing
with a hook rather than a convention — see `scripts/hooks/`.

## Layer ownership — the anti-duplication rule

| Layer | Owns | Must NOT hold |
|---|---|---|
| `CLAUDE.md` | gates, channels, environments, known issues | project history, people, "why is it like this" |
| `wiki/` | who/what/why, state, incidents, decisions | step-by-step procedures, raw data |
| `.claude/skills/` | how to do a task | facts about the client |
| `docs/` · `ops/` | mechanics, edge cases, data | anything a wiki page already says |

A fact in two layers will disagree within a month. When you find a duplicate,
delete the copy in the layer that does not own it and link instead.

## Page rules

- **One topic per page**, named for the topic, not the date.
- **Link liberally** with `[[page-name]]` or a relative path. A link to a page
  that does not exist yet is a to-do, not an error.
- **Dates are absolute.** "last month" is worthless in six months.
- **Cite the source** for a claim that came from outside: the ticket key, the
  file, the meeting, the commit. A wiki claim with no provenance cannot be
  checked, and an unverifiable claim gets deleted on the next lint.
- **Say what is uncertain.** "Believed, unverified" is a useful sentence.
- **Never delete a page that has gone wrong** — mark it `status: deprecated` and
  say what replaced it. A deleted page takes its own history with it, and the
  next agent re-derives the same mistake.
- Pages marked *(generated)* are overwritten by a sync target — never hand-edit
  them. A hook enforces this (`scripts/hooks/guard-generated-pages.py`).

## Operations

| Command | Does |
|---|---|
| `/wiki-ingest <source>` | summarize a source, integrate it into the pages it touches, update the index, append to the log |
| `/wiki-query <question>` | answer from the wiki with citations; file durable answers back as pages |
| `/wiki-lint [scope]` | contradictions, stale claims, orphans, broken links, index drift |
| `/wiki-close` | rewrite `hot.md` at the end of a session |
| `/wiki-contribute` | drop ONE attributed note in `wiki/inbox/` — fast lane, no review |
| `/wiki-triage` | curator pass: promote inbox notes into pages, merge, or reject with a reason |

## The two write-back lanes

> **LOAD-BEARING.** The asymmetry is the point, and the author guard on the
> auto-merge workflow is what makes the fast lane safe:
> [docs/PRIOR-ART.md](../docs/PRIOR-ART.md) §5.

Deliberately different, because they carry different risk:

| Lane | Review | Why |
|---|---|---|
| **inbox note** (`wiki/inbox/*.md`) | none — auto-merges | an unverified, attributed claim in a quarantine folder cannot mislead anyone who reads the frontmatter. Friction here means nobody contributes. |
| **behaviour change** (`CLAUDE.md`, a skill, a guard) | a human reviews | this changes what the agent DOES. |

`wiki/inbox/` holds **claims, not truths**, until a triage pass promotes them.
Treat an inbox note as "someone said" and a page as "we checked".

### Note frontmatter

```markdown
---
contributed_by: <name>
date: <YYYY-MM-DD>
confidence: verified | reported | guess
source: <ticket key, URL, meeting, or "direct observation">
---
```

Three lint gotchas worth knowing before you write the lint rules:

1. **An orphan page is not always a bug** — a page nothing links to may simply
   be new. Report it; do not delete it.
2. **A "stale" date is not a stale fact.** Age flags a page for re-reading, not
   for deletion.
3. **A contradiction between a page and an inbox note is the normal state.**
   That is what triage is for. Only page-vs-page contradictions are defects.
