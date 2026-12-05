# Index

Master page catalog. **Read this first.** Conventions: `SCHEMA.md`.

Pages marked *(generated)* are overwritten by a sync target — never hand-edit.

**The tables below are the pages to WRITE, not pages that exist.** This is a
fresh wiki: only `tech/environments` is written, as an example of the format. Each row is a slot — delete the rows that do not apply to your
engagement, and add a row the moment you create a page, because an agent reads
this file first and stops here. A page missing from this catalog does not exist
as far as the agent is concerned.

---

## org/

| Page | Summary |
|---|---|
| overview | the client, what we run for them, contract terms vs. measured performance, how work arrives |
| people | who is who, who decides what, who answers how fast, the agent's own identities |
| brand-voice | the client's voice for public copy · the crew voice for client-facing ticket comments |

## projects/

| Page | Summary |
|---|---|
| *(one page per workstream)* | the arc, what shipped, what is known-unshipped, open questions |

## ops/

| Page | Summary |
|---|---|
| playbooks | routing table for every recurring procedure + the standing rules |
| incidents | outage history and the guardrail each one produced |
| queue-health | the measured queue review: false-label rates, duplicates, where triggers do not fire |

## tech/

| Page | Summary |
|---|---|
| [environments](tech/environments.md) | **example page, written** — the environments, platform facts, the caches, the API gotchas |
| repos | this repo, its submodules, CI deploy scope, sibling repos |
| integrations | connectors, helper scripts, the credential map (names only — never values) |

---

## Infrastructure

| File | Purpose |
|---|---|
| [SCHEMA.md](SCHEMA.md) | conventions, ingest/query/lint workflows, layer ownership |
| [log.md](log.md) | append-only operation log |
| [hot.md](hot.md) | current focus and open questions; injected at session start, rewritten by `/wiki-close` |
| `inbox/` | unverified contributed notes awaiting triage |

Deep runbooks stay OUTSIDE the wiki — they are sources, linked from pages:
`docs/ARCHITECTURE.md` · `docs/RUNNER.md` · `docs/ATLASSIAN.md` ·
`.claude/skills/ticket-queue/SKILL.md` · `.claude/skills/routine-update/SKILL.md`
