#!/usr/bin/env python3
"""PreToolUse guard: refuse hand edits to GENERATED wiki pages.

A generated page is regenerated from its source YAML, so a hand edit survives
until the next sync and then vanishes — silently, with no diff to notice and no
error to read. The edit looks like it worked. That is the whole problem.

Wire it in .claude/settings.json:

    {"hooks": {"PreToolUse": [{"matcher": "Edit|Write|MultiEdit",
      "hooks": [{"type": "command",
                 "command": "python3 scripts/hooks/guard-generated-pages.py"}]}]}}

Exit 0 = allow. Exit 2 = block, and stderr is shown to the agent.

NOTE: a hook whose file is MISSING fails every matching tool call, with an error
that names the hook and not the cause. Keep the path right when you move it, and
if every Edit suddenly fails, check here first.
"""
import json
import os
import sys

# page -> the source to edit instead
GENERATED = {
    "wiki/ops/slot-registry.md": "ops/registry/slots.yaml + `make wiki-sync`",
}


def main():
    try:
        payload = json.load(sys.stdin)
    except Exception:
        return 0  # ponytail: fail OPEN. A guard that blocks on its own bug is worse than no guard.

    path = (payload.get("tool_input") or {}).get("file_path") or ""
    if not path:
        return 0
    rel = os.path.relpath(path, os.environ.get("CLAUDE_PROJECT_DIR", "."))
    source = GENERATED.get(rel.replace(os.sep, "/"))
    if source:
        print(
            f"{rel} is GENERATED — a hand edit is overwritten by the next sync "
            f"and nothing reports it.\nEdit {source} instead.",
            file=sys.stderr,
        )
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
