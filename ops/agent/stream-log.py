#!/usr/bin/env python3
"""Turn the agent's `stream-json` output into a readable log + token totals.

    claude -p "…" --output-format stream-json --verbose | stream-log.py

WHY. The default text output printed NOTHING until the agent finished, so a run
killed at the platform ceiling left an EMPTY log — on one ticket, 13.75 minutes
of completely invisible work between "starting" and the timeout. And no output
mode recorded tokens at all, while the platform's own report line carries
duration, billed duration and memory but NEVER tokens or billing: a cheap run
and an expensive one were indistinguishable.

So this does two things:

1. one log line per tool call, flushed immediately;
2. running token totals written to $AGENT_USAGE_FILE after EVERY turn, so a
   KILLED run still reports what it spent (with "complete": false).

The usage file is read back into the invocation result as an OBJECT, not a
string, so a log query can read usage.cache_read directly.
"""
import json
import os
import sys

USAGE_FILE = os.environ.get("AGENT_USAGE_FILE", "/tmp/agent-usage.json")

usage = {
    "turns": 0, "input": 0, "cache_write": 0, "cache_read": 0, "output": 0,
    "peak_context": 0, "tools": 0, "cost_usd": 0.0, "complete": False,
}


def flush_usage():
    """Write after every turn. A run killed mid-flight must still report."""
    try:
        tmp = USAGE_FILE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(usage, fh, separators=(",", ":"))
        os.replace(tmp, USAGE_FILE)
    except OSError:
        pass  # never let bookkeeping kill the run


def out(line):
    print(line, flush=True)


def short(v, n=160):
    s = v if isinstance(v, str) else json.dumps(v, default=str)
    s = " ".join(s.split())
    return s if len(s) <= n else s[:n] + "…"


def handle(ev):
    t = ev.get("type")

    if t == "system" and ev.get("subtype") == "init":
        out(f"session {ev.get('session_id', '?')} model={ev.get('model', '?')}")
        return

    if t == "assistant":
        msg = ev.get("message") or {}
        u = msg.get("usage") or {}
        usage["turns"] += 1
        usage["input"] += u.get("input_tokens", 0) or 0
        usage["cache_write"] += u.get("cache_creation_input_tokens", 0) or 0
        usage["cache_read"] += u.get("cache_read_input_tokens", 0) or 0
        usage["output"] += u.get("output_tokens", 0) or 0
        ctx = ((u.get("input_tokens", 0) or 0)
               + (u.get("cache_read_input_tokens", 0) or 0)
               + (u.get("cache_creation_input_tokens", 0) or 0))
        usage["peak_context"] = max(usage["peak_context"], ctx)
        for block in msg.get("content") or []:
            if block.get("type") == "tool_use":
                usage["tools"] += 1
                name = block.get("name", "?")
                inp = block.get("input") or {}
                # Bash is the interesting one; for everything else the first
                # identifying field is enough to follow the run.
                detail = inp.get("command") or inp.get("file_path") \
                    or inp.get("pattern") or inp.get("prompt") or inp
                out(f"  tool {name}: {short(detail)}")
            elif block.get("type") == "text" and (block.get("text") or "").strip():
                out(f"  say  {short(block['text'], 300)}")
        flush_usage()
        return

    if t == "user":
        # Tool results. Log only failures — successes are the normal case and
        # logging them all buries the signal.
        for block in (ev.get("message") or {}).get("content") or []:
            if block.get("type") == "tool_result" and block.get("is_error"):
                out(f"  ERR  {short(block.get('content'), 300)}")
        return

    if t == "result":
        usage["complete"] = True
        if isinstance(ev.get("total_cost_usd"), (int, float)):
            usage["cost_usd"] = ev["total_cost_usd"]
        flush_usage()
        out(f"result subtype={ev.get('subtype')} turns={usage['turns']} "
            f"tools={usage['tools']} "
            f"in={usage['input']} cache_r={usage['cache_read']} "
            f"out={usage['output']} cost=${usage['cost_usd']:.2f}")
        if ev.get("result"):
            out("--- agent report ---")
            out(str(ev["result"]))
        return


def main():
    flush_usage()  # exists from t=0, so a very early kill still reports zeros
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            ev = json.loads(line)
        except ValueError:
            # Not our JSON — pass it through rather than swallowing it. A line
            # we cannot parse is still something a human may need to see.
            out(line)
            continue
        try:
            handle(ev)
        except Exception as e:  # noqa: BLE001 — a logger must never kill the run
            out(f"  (stream-log: {type(e).__name__}: {e})")
    flush_usage()


if __name__ == "__main__":
    main()
