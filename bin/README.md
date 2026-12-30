# bin/: the agent's whole toolbox

Besides a few read-only commands (`scripts/hooks/guard-secrets.py`), the
unattended agent may run exactly these, by bare name
(`ops/agent/claude-settings.json`). Each is a two-line wrapper that runs the real
script from *this* tree, which on the serverless target is the read-only image.
The agent works in a separate copy and can write only its `wiki/` and the code
`code-pr` checks out, so nothing it writes is ever something it runs.

| Command | Runs | What it is for |
|---|---|---|
| `tracker` | `ops/tracker/tracker` | every ticket read and write ([the contract](../ops/tracker/CONTRACT.md)) |
| `triage` | `ops/queue/triage.py` | route a ticket: pipeline, triage, escalate, hands-off |
| `preflight` | `ops/queue/preflight.sh` | which channels work right now, with a positive control |
| `platform-api` | `ops/platform/api.sh` | the client platform's REST API; a body is a JSON or `field=text` argument |
| `purge` | `ops/platform/purge.sh` | purge caches and prove it landed |
| `progress` | `ops/agent/progress.sh` | the run's clock and evidence log |
| `knowledge` | `ops/agent/knowledge.sh` | save wiki notes and open a PR |
| `code-pr` | `ops/agent/code_pr.py` | check out a listed submodule, and open a PR with a fix |

Interactive sessions get `bin/` on PATH from a SessionStart hook in
`.claude/settings.json`.
