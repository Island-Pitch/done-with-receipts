---
status: example
updated: 2026-01-01
---

# Environments and platform facts

> **EXAMPLE PAGE.** It shows what a wiki page in this repo looks like: facts,
> each with a source, each with a date, some marked uncertain. Replace it with
> your client's real environments. The skill that uses these facts is
> [routine-update](../../.claude/skills/routine-update/SKILL.md); it holds the
> *how*, this page holds the *what*.

## Environments

| Environment | URL | Notes |
|---|---|---|
| Production | `https://example.test` | the client's live site. The agent writes here only through `platform-api` |
| Staging | `https://staging.example.test` | refreshed from production weekly; **media is not copied**, so judge layout here and images on production |

## The records API

- **List and search responses over ~12 KB can come back as HTTP 200 with an
  empty body.** It's an edge-layer bug in front of the origin, not the API.
  Always pass `_fields` on list and search calls. A single-record read with the
  full body has come back intact at 50 KB, so it isn't a hard cliff: test it,
  don't assume it. *Source: DESK-412 (2026-03-04), re-measured on DESK-588
  (2026-05-19).*
- **A write's response can't be your evidence.** The PATCH response sometimes
  echoes the old value. Re-read with a GET. *Source: DESK-412.*
- **Finding a record:** `slug_prefix` + `starts_on` is unique in practice.
  Fallback when that finds nothing: the same date with `status=draft`, because
  new records start as drafts. *Source: DESK-530 (2026-04-22).*
- Titles are **not** unique: two records titled "Summer Gala" existed in 2025
  and 2026. *Source: DESK-497.*

## Caches

Three layers, and a per-record save clears only that record's own URL:

1. page cache (about 10 minutes);
2. CDN, keyed on the asset's `?ver` value;
3. the homepage list, which is regenerated only on a site-wide purge.

So the homepage and the archive pages stay stale until `purge` runs.
*Source: `ops/platform/purge.sh`; incident DESK-301 (2026-02-11).*

## Open questions

- Believed, unverified: staging also blanks large responses. Nobody has measured
  it. *(2026-05-19)*
