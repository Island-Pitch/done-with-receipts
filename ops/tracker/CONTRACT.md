# The tracker contract

The agent and the runner never talk to Jira. They talk to **`tracker`**, and
`tracker` talks to an **adapter**. Jira Service Management is the adapter we
ship and run; a [HubSpot Service](../../docs/HUBSPOT.md) one ships too, tested
only against a mock so far. Swap in your own for any system that has:

- **issues** with a key, a type, a status and an assignee;
- **two kinds of comment**: *public*, which the requester sees, and *internal*,
  which only the team sees;
- **a workflow**: statuses, and moves between them;
- somewhere to **escalate** to: a second project, board or queue for the work
  the desk can't do itself.

Zendesk, Freshdesk, ServiceNow, Linear plus an email bridge, GitHub Issues with
a private-notes convention, a database table: if it has those four things, it
can sit behind this contract.

## Two layers, on purpose

| Layer | File | Owns |
|---|---|---|
| **policy** | `ops/tracker/tracker` | everything that must be true *whatever* the tracker: keys are validated, visibility is never guessed, a public comment passes the crew-voice gate, bodies come only from stdin, bad arguments are refused |
| **transport** | `ops/tracker/<name>/adapter` | talking to one system: auth, endpoints, payload formats, that system's quirks |

An adapter never re-implements policy, and the policy layer never knows which
system is behind it. `TRACKER=<name>` picks the adapter; the default is `jira`.

## The verbs

Every verb exits **0 on success** and **non-zero on any failure**, printing why
to stderr. "Not found", "no permission" and "bad credentials" are all failures:
never an empty success. Bodies are read from **stdin**, never from a path.

| Verb | Prints | Notes |
|---|---|---|
| `whoami` | the bot's account id | the id, not a display name: names can be copied |
| `count` | tickets visible in the desk project, unfiltered (cap 50) | the **positive control**. Zero means *blind*, not *idle*: it prints `0` and exits 3, and `claimable` and `recent` refuse the same way |
| `claimable` | keys assigned to the bot in a status listed in `CLAIMABLE_STATUSES`, oldest first | one per line |
| `recent DAYS` | `KEY<TAB>status<TAB>updated` for tickets updated in the last DAYS | includes closed tickets: clients reply to closure emails |
| `get KEY` | JSON: `key type project summary description status assignee reporter participants created updated` | `description` as plain text; people as account ids |
| `status KEY` | the status name | cheap read for the runner |
| `comments KEY` | JSON array, oldest first: `author created public body` | `public` is a boolean; `body` plain text |
| `comment KEY internal\|public` | nothing | body on stdin. Visibility is required and positional |
| `transitions KEY` | legal target statuses from here, one per line | |
| `transition KEY STATUS` | nothing | by **name**, case-insensitive. An illegal move fails and lists the legal ones; it never tries another |
| `assign KEY ACCOUNT` | nothing | account id |
| `escalate KEY TYPE SUMMARY` | the new key on the escalation project | body on stdin. Must create the item, link it to KEY, and **read the link back** before succeeding |
| `link-url KEY URL TITLE` | nothing | attach a URL (a pull request, a doc). Idempotent |

## Writing an adapter

1. Copy `ops/tracker/files/adapter`: it's the whole contract in about 200
   lines, against JSON files in a directory.
2. Implement each verb against your system. Keep credentials in the
   environment, read at call time, never printed.
3. Run the conformance test until it passes:

   ```bash
   TRACKER=yours CONFORMANCE_KEY=<a sandbox ticket> ops/tracker/conformance.sh
   ```

   It exercises every verb, including the failure paths: an unknown key must
   fail, and an illegal transition must fail without moving anything. The `files`
   adapter, and the Jira and HubSpot adapters (each against its mock in
   `scripts/demo/`), run it in `make test`.
4. Put your adapter's own quirks in comments next to the code that handles them.
   [docs/ATLASSIAN.md](../../docs/ATLASSIAN.md) is what that looks like for Jira.
