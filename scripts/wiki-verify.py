#!/usr/bin/env python3
"""Structure check on the wiki: index drift, broken local links, page count.

Deliberately NOT a content lint — that is `/wiki-lint`, which needs a model to
spot a contradiction. This is the cheap, deterministic half: it runs in CI, in
`make test`, and in under a second, and it catches the one failure that makes
the whole wiki useless, which is a page the index does not name. An agent reads
`index.md` first and stops there; a page missing from it is a page that does not
exist as far as the agent is concerned.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent / "wiki"
INFRA = {"index.md", "SCHEMA.md", "log.md", "hot.md"}


def main() -> int:
    if not ROOT.is_dir():
        print(f"no wiki at {ROOT}")
        return 1
    index = ROOT / "index.md"
    text = index.read_text()
    pages = sorted(p for p in ROOT.rglob("*.md") if p.name not in INFRA)
    problems = []

    for p in pages:
        rel = p.relative_to(ROOT).as_posix()
        if rel.startswith("inbox/"):
            continue  # inbox notes are claims awaiting triage, not catalogued pages
        # Match on the stem, not the path: the index may link it or merely name
        # it in a table, and both count as catalogued.
        if p.stem not in text:
            problems.append(f"page not in the index: {rel}")

    for link in re.findall(r"\[[^\]]+\]\(([^)#:]+\.md)\)", text):
        if not (index.parent / link).exists():
            problems.append(f"index links a missing page: {link}")

    counted = [p for p in pages if not p.relative_to(ROOT).as_posix().startswith("inbox/")]
    notes = len(pages) - len(counted)
    print(f"{len(counted)} page(s), {notes} inbox note(s), {len(problems)} problem(s)")
    for x in problems:
        print("  " + x)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
