---
name: routine-update
description: EXAMPLE work-pipeline skill. Apply a routine update (swap the image or the copy on ONE existing record) to the client's platform. Called by ticket-queue §4 when triage routes a ticket to the `routine_update` family; use directly when asked to "swap the image on", "update the copy for", or "replace the artwork for" an existing item.
---

# Routine update — an example pipeline

> **This is a toy.** It shows the shape a work-pipeline skill takes, against a
> generic records API (`/v1/records`). Your client's data model replaces every
> field name here. The invariants (§0, and the ⛔ lines) are what to keep.
> Platform facts this skill relies on live in the wiki, not here:
> [wiki/tech/environments.md](../../../wiki/tech/environments.md).

**Input:** one desk ticket, already claimed by `ticket-queue`, whose ask is "put
this new image (or text) on that existing thing". **Output, back to the queue
skill:** the record id, its public URL, what changed, and whether it was
verified. The queue skill does the purge, the public reply and the transition.

---

## §0 What a wrong run looks like here

Every one of these ends in a run that says "done":

- **The write landed on the wrong record.** Two records with similar titles; the
  search matched the older one. The field now holds the new image, so a check of
  *your own write* passes.
- **The update was already live.** The client re-sent something they'd already
  got. You "applied" it again and reported work that changed nothing.
- **You verified the field, not the page.** The record holds the new value; the
  page the client looks at still serves the old one from a cache.

So: find the record on stable data, check it isn't already live, and verify what
the *client* sees.

## §1 Read the ask yourself

Read the ticket body and open the attachment. **Don't trust fields an upstream
filer inferred** (a parsed date, a guessed record name). The attachment is the
truth for anything the client cares about.

Count the asks (ticket-queue §3b). More than one record is not a routine update:
hand it back to the queue skill as `multi_part_update`.

## §2 Find exactly one record, on stable data

```bash
platform-api GET '/v1/records?slug_prefix=summer-gala&starts_on=2026-07-18&_fields=id,slug,title,status,starts_at,image_id,url'
```

- Match on **a date, an id or a slug prefix**, never on a title. Titles get
  edited and they collide.
- Always pass `_fields`: see the response-size note in the wiki page above.
- **Exactly one** match → go on. **Zero** → re-check with the fallback the wiki
  page lists *before* concluding the record doesn't exist. **More than one →
  stop**, internal-comment the candidates by id, and escalate. Never pick.

## §3 Is it already live?

Compare what the record holds now with what the ticket asks for. If it already
matches, the work is a **reply, not a write**: tell the queue skill "already
live since <date>, nothing changed", with the evidence.

## §4 Write, then prove it

1. **Record the before.** Post the current value as an internal comment first.
   It is the backup, and it is the next run's evidence if this one is killed:

   ```bash
   tracker comment DESK-123 internal <<'EOF2'
   Before: record 48213 image_id=901 (summer-gala-2026-07-18). Replacing with the attached artwork.
   EOF2
   ```

2. **Write only the field the ask names**, as one single-quoted JSON argument:

   ```bash
   platform-api PATCH /v1/records/48213 '{"image_id": 1177}'
   ```

   Inside it, write every apostrophe as `'\''`, or it ends the shell quote
   (`\u0027` does not work: it arrives as a plain apostrophe):

   ```bash
   platform-api PATCH /v1/records/48213 '{"title": "Anna'\''s \"Big\" Gala"}'
   ```

   Long text with no `{` in it can instead come on stdin, as `FIELD=- <<'EOF2'`.
   FIELD is the platform's own name for that field, as a GET shows it, and stdin
   is only its text: no JSON, no second `name=`. Never put `{` and a quote in a
   heredoc: Claude Code refuses it.

3. **Re-read it.** The write's response is not the proof; a fresh GET is:

   ```bash
   platform-api GET '/v1/records/48213?_fields=id,image_id,status,url'
   ```

4. **Log it, with the id**, the moment it's verified:

   ```bash
   progress "record 48213 image_id 901 -> 1177, re-read matches"
   ```

5. **Check the page the client sees**, cache-busted
   (`platform-api` can't do this; the queue skill's `purge` verifies it after
   the one site-wide purge). Until then, report it as "written, not yet visible".

> TIER-2: "re-read and compare" is prose here because this is a toy. In your
> pipeline, make the compare a tool that exits non-zero on a mismatch
> (docs/TOOLING.md): a model comparing two values by eye is the check most
> likely to say "matches" when it doesn't.

## ⛔ Never, without a person

- ⛔ Change an identity field: date, time, location, slug, price. Say what you
  *would* change and hand it back.
- ⛔ Publish anything. A routine update edits an existing record; it never
  creates one, and it never changes a record's `status`.
- ⛔ Touch a second record because "it looked related".
