# bin/: the agent's whole toolbox

The unattended agent may run exactly these commands, by bare name
(`ops/agent/claude-settings.json`). Each is a two-line wrapper that runs the real
script from *this* tree, which on the serverless target is the read-only image.
The agent works in a separate copy and can write only its `wiki/`, so nothing it
writes is ever something it runs.

| Command | Runs | What it is for |
|---|---|---|
| `tracker` | `ops/tracker/tracker` | every ticket read and write ([the contract](../ops/tracker/CONTRACT.md)) |
| `triage` | `ops/queue/triage.py` | route a ticket: pipeline, triage, escalate, hands-off |
| `preflight` | `ops/queue/preflight.sh` | which channels work right now, with a positive control |
| `platform-api` | `ops/platform/api.sh` | the client platform's REST API; a body is a JSON or `field=text` argument |
| `purge` | `ops/platform/purge.sh` | purge caches and prove it landed |
| `progress` | `ops/agent/progress.sh` | the run's clock and evidence log |
| `knowledge` | `ops/agent/knowledge.sh` | save wiki notes and open a PR; the agent's only git |

Two of these refuse on the agent's behalf. Unattended, `platform-api` will not
write to a record the ticket does not cover, and `tracker` will not close a
ticket that is not finished, park one in silence, or post a reply that is long,
technical or carries a made-up link. A refusal exits 3 and says what to do
instead ([docs/CHECKS.md](../docs/CHECKS.md)). A fork's own lookup tools go
here too; its scope hook (`ops/queue/scope`) does not, because the agent never
calls it.

Interactive sessions get `bin/` on PATH from a SessionStart hook in
`.claude/settings.json`.
