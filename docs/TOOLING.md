# CLI helper rules

Every helper in `ops/` looks the way it does because of a specific failure. The
rules below are the generalisation. They read as paranoid; each one cost a real
run.

## 1. Resolve the repo root from the script, never from `$PWD`

```bash
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/lib/envfile.sh"
```

The shell's working directory persists between an agent's tool calls but
exported variables do not, so any `cd` into a submodule silently orphans
`. ./.env`. The call then runs **unauthenticated** — and Jira answers an
unauthenticated search with `200` and an empty list, not `401`. That has caused
a sweep to report "(none)" with two stale tickets sitting in it, and bit three
more times in one session before the helpers were centralised.

## 2. Source `.env` with an `if`, never with `[ -f … ] && …`

`ops/lib/envfile.sh` is **sourced**, so its last command's status becomes the
status of the `.` line in the caller. With no `.env`, `[ -f ]` is false, so the
`&&` form returns 1 — and under `set -e` that **kills the caller on the spot,
silently, before it prints a byte**.

No `.env` is the *normal* case on an unattended runner, where credentials arrive
as environment variables. So that bug made every helper exit silently there. It
reached production only when a batch of merges shipped at once, and was caught
by a self-test reading an empty REST probe.

It also has to be worktree-aware: a worktree has no `.env` (it is gitignored and
lives in the main checkout). Order: an explicit `ENV_FILE`, then this checkout,
then the main checkout a worktree hangs off. **Never search upward blindly** —
that can pick up somebody else's `.env` from a parent directory.

## 3. Every zero needs a positive control

A query that returns "nothing" must prove it *could* have returned something.
Run it unfiltered, assert a non-zero count against something that must never be
empty, or assert the response carries the keys you expect. Report `unrun`, never
`none`, when the control fails.

Compute and parse in **separate statements**. Piped together under `set -o
pipefail`, a failed fetch made both the parser fallback and an `|| echo -1` fire,
so the count became `"-1\n-1"` — which matches neither `-1` nor `0` and fell
through to the **success** branch. The guard against a false green was itself
failing open.

## 4. Refuse an unknown argument; never ignore it

```bash
for a in "$@"; do case "$a" in
  --json|--human|-h|--help) ;;
  *) echo "unknown argument: $a" >&2; echo "usage: …" >&2; exit 2 ;;
esac; done
```

A helper once printed a clean, correct report for `--bogus`, which tells the
caller its flag was understood. On a **write path** this is worse than
cosmetic: an unrecognised third argument was ignored in silence and a real
transition fired on a live client ticket. If a flag has an env-var twin, honour
both and refuse everything else.

## 5. Validate the shape of every argument, not just the count

An invented *subcommand* is the dangerous shape, because it passes an arity
check:

- `api.sh get-post 12345` → two arguments, so it reached `curl` as the HTTP
  method `get-post`.
- `api.sh get posts 12345` → a valid method, so it concatenated to
  `…/apiposts`, which an edge returns as an HTML 400 that says nothing about
  usage. One run read that as "the API is broken" and spent **sixteen
  consecutive calls** permuting flags against it, having got the first five
  calls of the procedure exactly right.
- `comment.sh bogus-subcommand 12345` → aimed a real comment at Jira with
  `12345` as the body. With a valid-looking key it would have **posted to a
  client-visible desk**.

So: check the method is an HTTP verb, the path starts with `/`, the key matches
`^[A-Z]+-[0-9]{1,6}$`. And when you reject, **print the shape you do accept**
with a worked example.

## 6. Print only identifiers your matcher accepts

A transition tool printed a table of three identifiers and matched on one of
them, exactly and case-sensitively. A run asked for `"In Progress"` against a
legal `"In progress"`, was refused over one capital, then tried the transition
name and the id — the other two columns of the table the error had just printed
— and was refused both times. Three wasted turns. **Printing a value and
rejecting it is worse than an unhelpful error.**

## 7. Check credentials last, after every argument

Checked first, a typo'd flag with no `.env` reports "no JIRA_EMAIL" instead of
its real error, and `--dry-run` demands a token it never uses. Validate
arguments, then resolve credentials just before the first request.

## 8. `|| true` around an optional credential lookup

Under `set -e` a failing or missing credential-store binary ends the script right
there, silently, **before** the error message that would say what is missing.
Let it fail, then report.

## 9. Bound your own probes to the caller's budget

An agent's Bash call has a timeout (often ~2 minutes). A probe that can exceed
it is not a probe — the whole preflight gets killed and the procedure cannot
complete *at all*, attended or not.

`ConnectTimeout` does not help when the hang is in **auth**: a credential agent
whose socket exists but is locked can block ~60s per attempt. Two attempts then
cost 122s. Enforce a wall-clock bound yourself, and make the bound overridable
so a slower host can raise it and the test suite can prove the bound fires.

Two details that make a bounded probe actually bounded:

- **Put the probe in its own process group** (`set -m`) so the kill reaches its
  children. Killing the leader alone is not enough *and the failure is silent*:
  if the caller pipes into `grep`, an orphaned grandchild still holding stdout
  keeps the pipe open, and `grep` blocks forever on EOF — the "bounded" probe
  hangs exactly as long as the unbounded one.
- **Redirect the reaper's own noise.** The shell prints `Terminated: 15` when it
  reaps a killed background job, and that line lands in the agent's tool result
  where it reads as an error from the probe itself.

**Do not "optimise away" a slow probe.** A ~26s pass is normal when a credential
agent is genuinely in the signing path; measuring its duration and assuming
failure would report the tier down on a **working** channel and silently
downgrade every run.

## 10. Retry without the batch flag before calling a tier down

`BatchMode=yes` suppresses a credential agent's approval prompt, so it reports
failure while the real command works. A negative must be retried without it —
**but only when an operator is present**. Unattended, a prompt needs a human, so
report the tier down instead of waiting for it.

## 11. One audited place for each secret

Credentials are read at call time and live only in the process's memory. They
are **never printed, logged, or written to disk**. One entry point per secret
means secret handling stays in one place you can audit — which is the actual
argument for these helpers existing at all.

Order: `.env` first, interactive store second, and treat that second as
**operator-present only**. If a `.env` credential is stale, flag it on the
ticket for rotation; do not hunt for it unattended.

## 12. Output format is an interface

```bash
curl -s -w '\nHTTP %{http_code}\n' …
```

That status line is appended **after** the body, so the output is **not valid
JSON**. Piping it into a parser fails with `Extra data: line 2 column 1` — which
reads like a malformed API response rather than a formatting artefact, and costs
a debugging round-trip. Either document it loudly (`| sed '$d'` to strip, keep it
to assert the status) or offer a `--json` mode that emits parseable output. The
sweep tools get a `--json` and a `--human` mode for exactly this reason.

## 13. Give every tool a `--selftest`

A tool whose correctness lives in a comment is a tool that will drift. The suite
should run the real code paths against stubbed binaries — a fake `ssh` that
never returns (to prove the bound fires), a fake credential-minting script, a
stubbed `claude` (to prove the loser credential is unset). If a property is
load-bearing, assert it mechanically.

## 14. Make the agent's own bookkeeping a tool

The agent's Bash allow list has no `echo`, and a denied command under `claude -p`
simply fails — so `echo … >> "$LOG"` would silently never write. Widening the
allow list to `echo` with redirects outside the repo is a far bigger grant than
one script that can only append to one file. `ops/agent/progress.sh` is that
script, and it answers with the clock every time, because the agent logs right
after a write — exactly when it should be deciding whether to start the next
thing.

## 15. A rule the agent must follow every time is a refusal, not a sentence

"Ask before touching a page the ticket does not name" was in the skill, in
bold, and a small model and a frontier model both skipped it on the same
tickets. A sentence is followed most of the time. If "most of the time" is not
good enough, move the rule into the tool the agent has to use anyway, and make
the tool refuse with exit 3 and the exact next command. `ops/agent/receipts.py`
holds the four that every client needs (which record, when to close, when to
park, what a reply may say); a fork feeds them from its own lookups.
[CHECKS.md](CHECKS.md) is the pattern and its limits.

A refusal has three parts, in this order: what was refused, the reason in the
client's terms, and the command to run instead. One that only says "denied"
sends the agent looking for another way in.
