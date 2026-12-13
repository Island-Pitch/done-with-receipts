---
name: build-checks
description: Turn this client's wiki into the lookup tools that make the agent's rules hold on every run. Reads the wiki, the incident log and the completed tickets, finds every rule a run has broken or could break, and writes the client's scope hook and lookups that feed the built-in checks (ask first, finish first, tell them first, ask-do-not-escalate, say it plainly). Use when forking the framework for a new client, after any incident or correction from the client, when asked to "build the checks", "harden the agent", "why did the bot do that again", or when a benchmark shows two different models failing the same ticket.
---

# Build the checks: from the wiki's rules to tools

Read [docs/CHECKS.md](../../../docs/CHECKS.md) first. It explains the
checks, the verbs (`grant`, `owe`, `ask`, `hold`, `reader`, `note`) and what a check cannot do.
This skill is how you fill in the client's half.

**The goal.** Any model, large or small, finishes a ticket the way this
client's best run did, and tells the client so in the client's own words. A
rule gets you there only if it holds on the run where the agent did not read
it. So every rule that matters ends as a tool with a test, and the wiki keeps
the reason.

⛔ **This skill writes tools and tests. It never touches the client's platform
or a live ticket**, and it never weakens a check to make a benchmark pass.

## 1. Collect the rules

Read, in this order, and write down every sentence that says *always*, *never*,
*must*, *before*, *only*, *ask*, or names a person who decides:

1. `wiki/index.md`, then every page it lists under operations, incidents and
   people. The incident log is the richest source: each entry is a rule that
   was once only a sentence.
2. The work-pipeline skill and `.claude/skills/ticket-queue/SKILL.md`.
3. The client's voice or style guide, if the wiki has one.
4. The completed tickets (`tracker` history, or the benchmark's cases): for
   each, what was written, what was left alone, how it ended, what was said.
5. The benchmark's results, if this fork runs one (`docs/BENCHMARK.md`).
   **A ticket two different models fail the same way is a missing tool, not a
   weak model.** Start there.

Write the list into `wiki/ops/checks.md`: one row per rule, with the page or
ticket that taught it. That page is the map from "why" to "which tool".

## 2. Sort each rule into a shape

| The rule says | Shape | What you write |
|---|---|---|
| "X goes with Y" (a parent page, a sibling record, a series) | **grant** | the scope hook grants Y when the ticket names X and the condition holds |
| "when you change X, Y must change too" | **grant + owe** | the same, plus `owe Y FIELD VALUE` so the ticket cannot close without it |
| "the ticket's own attachment goes on the ticket's own record" | **owe** | read the ticket's fields, owe the write unless it is already true |
| "a person decides this kind of request" (money, access, anything irreversible) | **hold** | a `never_autonomous` family in `ops/queue/scenarios.yaml`; `triage` calls `hold` for you |
| "match on the stable field, never the label" | **lookup** | a `bin/` tool that does the match and prints the one answer |
| "it depends on what the attachment shows" | **lookup the agent calls** | a `bin/` tool that prints the options and grants only on the answer given |
| "never say X to the client" / "always say it this way" | **reply words** | add to `REPLY_TOOLING_WORDS`; keep the positive guidance in the voice page |
| "ask the client before Z" | **ask** | when the hook can tell Z applies (a second record sharing what this ticket replaces, an attachment with no date), `ask Z FIELD VALUE "question"`: the ticket waits on the answer, and the answer becomes an owed write. When it cannot tell, ask-first already refuses any record no rule granted |
| "the reply goes to this person" | **reader** | `reader NAME`; the reply check requires the name |
| "this field must be refreshed from the attachment" | **owe, any value** | `owe ID FIELD * "why"`: the ticket cannot close until that field was written |
| "tell the client why / what to expect" (a record was reused, a shared page lags) | **reply point** | when the hook can see the fact, `note "Put in your public comment: ..."` with the link resolved; facts and order, not finished sentences |
| "on every ticket of this kind, X must happen" | **owe, any value** | `owe ID FIELD * "why"`, never a `note`: a note is not enforced, and strong and weak models alike skip it |
| "for this kind of ticket, run this" | **note** | `note "..."` with the exact command; `triage` prints it |

If a rule fits no row, it is either a sentence that can stay a sentence
(nothing breaks when it is skipped) or a new check. Propose a new check to a
human; do not improvise one.

## 3. Write the scope hook first

`ops/queue/scope KEY` runs once per ticket before the agent's first write or
close, with the agent's environment. It is the only place a rule holds without
the agent's cooperation, so put everything here that the ticket and the
platform alone can decide.

```python
#!/usr/bin/env python3
"""What this ticket covers, per the wiki. Rule -> page that taught it:
   series parent follows the next date   wiki/ops/<page>.md
"""
import json, os, subprocess, sys
key = sys.argv[1]
tell = lambda *a: subprocess.run(["python3", os.environ["AGENT_TOOLS"] + "/ops/agent/receipts.py", *map(str, a)])
ticket = json.loads(subprocess.run(["tracker", "get", key], capture_output=True, text=True).stdout)
# ...read the platform with platform-api GET, decide, then:
# tell("grant", parent_id, "the parent page carries the next date's artwork")
# tell("owe", parent_id, "image", new_image_id, "the parent page carries the next date's artwork")
```

Keep to the rules in docs/CHECKS.md § *Rules for a lookup*: grant narrowly, owe
only what is not already true, do the comparison in the tool, and say so when
the answer is "leave it alone". Above all, a lookup that could not look (its
data is missing, empty or out of date) says that, in words distinct from
"none": it tries a cheap second source such as the live platform, or tells the
agent to do the ticket's own record, not ask the client about the gap, and note
internally what was not checked (`gap "what"` records it, and the ticket cannot
close until that internal comment exists). Its `--selftest` covers the empty source.
Follow [docs/TOOLING.md](../../../docs/TOOLING.md)
for everything else a helper must do, `--selftest` included.

## 4. Then the lookups the agent calls

One tool per question the agent keeps getting wrong, in `bin/`, added to the
allow list in `ops/agent/claude-settings.json`. Each prints the conclusion and
the exact next command. Name it in the work-pipeline skill in one line, at the
step where it is needed. If it needs a paragraph of explanation, the tool is
printing the wrong thing.

Set `ASK_FIRST_HINT` in `ops/agent/config.sh` to the one lookup worth trying
before the agent asks the client.

## 5. One case that fires, one that stays quiet

For every rule, add two benchmark cases from real completed tickets: one where
the rule applies, and its nearest neighbour where it must not (the same kind of
ticket where the right answer was to leave the second record alone). A check
with only the first case will, sooner or later, turn a correct write into a
question to the client.

Dry-run before spending model time: build the sandbox, run the hook, and
compare what it grants and owes with what the completed ticket actually wrote.
They should be the same list. Check too that the sandbox holds every record a
lookup can name; a write to a missing record fails and reads as an agent fault.

## 6. Measure with and without

Run the benchmark on the same tickets with the lookups off and on, three rounds
each, on the model you run today and on the smallest model you would consider.
Read the replies too, not only the verdicts: length, plumbing words, links that
work, and whether each claim is true.

Include tickets you did **not** tune the lookups on, replayed with the data as
it stood on the ticket's date. That is where a lookup with an empty or stale
source shows itself: it answers "no match", the checks refuse a correct write,
and the run does worse than with no checks at all.

Keep a tool when matches go up and no ticket moves from "matched" to "asked
when it should have acted". Remove one that does not earn its place: every
refusal is a way for a correct run to stall.

## 7. Write down what you built

Update `wiki/ops/checks.md` with the tool each rule became and the cases that
prove it, add the page to `wiki/index.md`, and log it in `wiki/log.md`. Then
open the pull request. Never merge it yourself.
