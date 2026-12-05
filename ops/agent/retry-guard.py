#!/usr/bin/env python3
"""Count recent automated stops on a ticket — the retry guard's one fact.

    ops/tracker/tracker comments KEY | retry-guard.py [HOURS]

Prints a single integer: how many "Automated run stopped" notes the bot posted
on this ticket inside the window (default 6h).

WHY. One ticket was retried three times in 30 minutes. Each run hit the ceiling
having written nothing, because each started cold with the same plan, and the
timeout note gave the next run nothing it could do differently. That is ~41
minutes of runtime buying one fact already known after the first stop. The
runner calls this before starting the agent; at the limit it hands the ticket to
a human instead of running the same plan again.

Matches the note's OPENING words only, so a human quoting it later in a reply
does not count. Any parse failure prints 0: an unreadable comment list must
never block work by itself — the guard FAILS OPEN, and the agent's own budget
still bounds the run.
"""
import json
import os
import sys
from datetime import datetime, timedelta, timezone

PREFIXES = ("Automated run stopped", "Automated run hit the time limit")
BOT = os.environ.get("BOT_ACCOUNT_ID", "")  # display names are spoofable


def text_of(node):
    """Flatten an ADF body (or a plain string) to text."""
    if isinstance(node, str):
        return node
    if isinstance(node, dict):
        return (node.get("text") or "") + "".join(
            text_of(c) for c in node.get("content") or [])
    if isinstance(node, list):
        return "".join(text_of(c) for c in node)
    return ""


def parse_ts(s):
    for fmt in ("%Y-%m-%dT%H:%M:%S.%f%z", "%Y-%m-%dT%H:%M:%S%z"):
        try:
            return datetime.strptime(s, fmt)
        except (TypeError, ValueError):
            continue
    return None


def count(doc, hours, now=None):
    now = now or datetime.now(timezone.utc)
    since = now - timedelta(hours=hours)
    n = 0
    # `tracker comments` prints a list of {author, created, public, body}.
    for c in doc if isinstance(doc, list) else []:
        if c.get("author") != BOT:
            continue
        when = parse_ts(c.get("created"))
        if when is None or when < since:
            continue
        if text_of(c.get("body")).lstrip().startswith(PREFIXES):
            n += 1
    return n


def main():
    try:
        hours = float(sys.argv[1]) if len(sys.argv) > 1 else 6.0
    except ValueError:
        hours = 6.0
    try:
        doc = json.load(sys.stdin)
    except ValueError:
        print(0)
        return
    # GUARD_NOW lets the tests pin the clock; never set in production.
    now = parse_ts(os.environ["GUARD_NOW"]) if os.environ.get("GUARD_NOW") else None
    print(count(doc, hours, now))


if __name__ == "__main__":
    main()
