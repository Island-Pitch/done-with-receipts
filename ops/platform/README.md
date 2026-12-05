# The platform adapter

`ops/platform/` is the only client-coupled directory in `ops/`. Everything else
is portable.

The agent reaches the client's system through **two tiers**, and the contract is
deliberately small.

## Tier 1 — REST (`api.sh`)

Ships here, generic. Basic auth, env-driven base URL, one entry point so secret
handling stays auditable. Covers most content work: status, fields, media
upload, record create/update.

What you may need to adapt:

- **Auth scheme.** Swap Basic for a bearer header if that is what your platform
  takes. Keep it to one place.
- **Response-size quirks.** One real platform silently returns an empty body
  with HTTP 200 for any response over a size threshold — an edge/WAF bug in front of the
  origin, not the application. The fix was *always* pass a field-narrowing
  parameter on list and search calls. Find out whether yours has an equivalent
  before you trust a large read, and **test it rather than assuming a hard
  cliff**: the same endpoint later returned a much larger body intact.
- **Write-response blanking.** Where a write's response is unreliable, the POST
  response **cannot be your evidence**. Safe read-modify-write: save the current
  value to a file as a backup; assert your target string occurs **exactly once**
  before replacing it; assert the expected length delta and that the content
  still ends where it should; write; **re-read and compare byte-for-byte** — that
  is the proof; restore from the backup on any mismatch.

## Tier 2 — the shell tier

Whatever REST cannot reach: deep writes, direct database access, and the
site-wide cache purge. Provide it as a script in this directory.

Three rules:

- **Optional, never required.** Absent means REST-only, and the operations that
  need it **escalate**. Adding the key later turns the tier on with no redeploy;
  a key removed or rotated badly degrades the agent instead of breaking it.
- **Host keys baked at build time, `StrictHostKeyChecking yes`.** An unattended
  agent holding production credentials must not accept an unknown host key.
- **System-wide ssh config, not `$HOME`.** The two runner targets run as
  different users and only one of them is predictable; anything under a
  mode-700 home directory is invisible to the other, and the client then reports
  only a generic "cannot connect" with no clue why.

## Tier 2's one mandatory operation: the purge

```bash
ops/platform/purge.sh prod
```

- **Site-wide, once, after the last write** — not per item. Per-record saves
  purge only that record's own URL, so indexes and archives keep serving stale
  content.
- **It must verify itself**, with a unique query string and a cache-miss header.
  A half-purged cache looks exactly like a purged one; this is the step whose
  failure is otherwise completely invisible.
- **Run every layer in one session.** One real stack needed four purges (page,
  CDN, object, plus an application-level transient version bump); done as
  separate connections it took over two minutes and had to be backgrounded —
  as one session, ~32s in the foreground.
- If the tier is unavailable, **say so in the report**. Do not imply the site is
  fully updated.

## What the rest of the system assumes

If your adapter provides these, nothing else needs to change:

| Need | Used by |
|---|---|
| authenticated read of a record by id | triage, verification |
| authenticated write of fields on a record | the pipeline skill |
| a way to **find** a record by stable data (date, id, slug) — **never by title** | the pipeline skill |
| media upload | the pipeline skill |
| a self-verifying site-wide purge | the queue skill's closing step |
| a cheap authenticated probe (e.g. "who am I") returning a real HTTP status | `ops/queue/preflight.sh`, the runner self-test |

That last one matters more than it looks. The self-test distinguishes "the
platform answered something other than 200" (an outage — `degraded`, keep the
deploy) from "our helper produced no HTTP status at all" (our bug — `error`,
roll back). A probe that cannot tell those apart makes auto-rollback unsafe.

## Finding records

Give the skill **one tool** for this and forbid hand-rolled searching.

A matcher must: search drafts as well as published records; filter on the stable
key; report a discrepancy rather than silently adjusting it; and always narrow
fields. One run without such a tool spent **64 of its 74 calls** fetching a
100-record page into a file and trying to `grep` an id next to a title match —
which cannot work, because the JSON is one single line.

Exactly one match → act. Zero → check the documented fallback *before*
concluding "new". More than one → **stop and escalate.**
