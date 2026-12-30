#!/usr/bin/env python3
"""The agent's way to propose a code fix in one of the project's submodules. A person merges it.

  code-pr list                       the submodules it may work in
  code-pr open NAME                  check out a fresh copy under /tmp/code/NAME to read and edit
  code-pr status NAME                what has changed
  code-pr ship NAME "PR title"       check the change, push a new branch, open the PR; the body on stdin

ops/agent/code-repos.json lists them. One entry per submodule:
  {"name": "app", "repo": "org/app", "base": "main", "may_change": "src/.+\\\\.tsx?", "draft": false}
may_change is a pattern for whole paths. Keep out whatever a pull request's own build runs with credentials:
ticket text can steer the agent, and that build would run what it wrote before anyone reviewed it.

Takes no git arguments, like knowledge.sh and for the same reasons. Needs the client's own GitHub login
(github_app.py): a shared token could reach other clients.
"""
import base64
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
TREES, GITDIRS = "/tmp/code", "/tmp/agent-code-git"  # guard-secrets.py keeps the agent out of /tmp/agent-*
REMOTE = "https://github.com/{}.git"
MAX_FILES, MAX_LINES = 12, 600
# Never, whatever may_change says: hidden files, workflows, build and package settings, agent instructions.
NEVER = re.compile(r"(^|/)(\.|Dockerfile|Makefile|CLAUDE\.md|AGENTS\.md)|\.config\.|(^|/)(package|tsconfig|composer)[^/]*\.(json|lock)$|\.lock$")
SECRET = re.compile(r"AKIA[0-9A-Z]{16}|ATATT[\w-]{10,}|sk-ant-[\w-]{10,}|gh[pousr]_\w{20,}|-----BEGIN [A-Z ]*PRIVATE KEY")


class Refused(Exception):
    pass


def lanes():
    found = json.load(open(f"{HERE}/code-repos.json", encoding="utf-8"))
    for x in found:
        if not re.fullmatch(r"[\w-]+", x["name"]) or not re.fullmatch(r"[\w.-]+/[\w.-]+", x["repo"]) or not x["base"] or not x["may_change"]:
            raise ValueError(f"bad entry in code-repos.json: {x}")
        re.compile(x["may_change"])
    return {x["name"]: x for x in found}


def client_repos(own):
    """Every repository this install may write to: its own (the wiki), then the submodules."""
    return list(dict.fromkeys([own] + [x["repo"] for x in lanes().values()]))


def git(name, *a, token=None):
    tree = f"{TREES}/{name}"
    env = {"PATH": os.environ["PATH"], "HOME": "/tmp", "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
    if token:  # in the environment, so it never shows in a process list or a file
        auth = base64.b64encode(f"x-access-token:{token}".encode()).decode()
        env |= {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "http.https://github.com/.extraHeader",
                "GIT_CONFIG_VALUE_0": f"Authorization: Basic {auth}"}
    p = subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", f"--git-dir={GITDIRS}/{name}",
                        f"--work-tree={tree}", *a], env=env, cwd=tree, capture_output=True, text=True, timeout=120)
    if p.returncode:
        raise RuntimeError(f"git {a[0]} failed: {p.stderr[-300:]}")
    return p.stdout


def gh(token, repo, path, body=None):
    req = urllib.request.Request(f"https://api.github.com/repos/{repo}{path}", data=None if body is None else json.dumps(body).encode(),
                                 headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def login():
    if not os.environ.get("GITHUB_TOKEN_PROVED_FOR") or not os.environ.get("GITHUB_TOKEN"):
        raise Refused("this run has no GitHub login of its own, so it can't propose code. Describe the fix in an internal comment")
    return os.environ["GITHUB_TOKEN"]


def open_(lane):
    token, name = login(), lane["name"]
    for d in (f"{TREES}/{name}", f"{GITDIRS}/{name}"):
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(d)
    git(name, "init", "-q")
    git(name, "fetch", "-q", "--depth=1", REMOTE.format(lane["repo"]), lane["base"], token=token)
    git(name, "checkout", "-q", "-B", "work", "FETCH_HEAD")
    return f"{lane['repo']} at {lane['base']} is in {TREES}/{name}. You may change: {lane['may_change']}"


def check(lane, raw, numstat, diff, text):
    """raw: `git diff --raw -z`. Refuses anything a person should do instead."""
    parts = raw.split("\0")[:-1]
    changes = list(zip(parts[::2], parts[1::2]))
    if not changes:
        raise Refused("no files were changed")
    if len(changes) > MAX_FILES:
        raise Refused(f"it touches {len(changes)} files; the limit is {MAX_FILES}")
    for meta, path in changes:
        old, new, *_, kind = meta.lstrip(":").split()
        if kind == "D":
            raise Refused(f"it deletes {path}")
        if new not in ("100644", "100755") or new != "100644" and new != old:
            raise Refused(f"it changes the file type of {path}")
        if not re.fullmatch(lane["may_change"], path) or NEVER.search(path):
            raise Refused(f"it changes {path}, which a person has to change")
    lines = sum(int(n) if n.isdigit() else MAX_LINES + 1 for r in numstat.splitlines() for n in r.split("\t")[:2])
    if lines > MAX_LINES:
        raise Refused(f"it changes {lines} lines; the limit is {MAX_LINES}")
    if SECRET.search(diff) or SECRET.search(text):
        raise Refused("it looks like it holds a key")
    return len(changes)


def ship(lane, title, body):
    token, name, repo, draft = login(), lane["name"], lane["repo"], bool(lane.get("draft"))
    ticket = os.environ.get("TICKET") or "sweep"
    if not re.fullmatch(r"[\w-]+", ticket) or not title.strip() or not body.strip():
        raise Refused("it needs a ticket, a title and a body")
    if not os.path.isdir(f"{GITDIRS}/{name}"):
        raise Refused(f"nothing is checked out; run: code-pr open {name}")
    for p in gh(token, repo, f"/pulls?state=open&base={lane['base']}&per_page=100"):
        if p["head"]["ref"].startswith(f"agent/{ticket}-"):
            raise Refused(f"there is already an open pull request for this ticket: {p['html_url']}")
    git(name, "add", "-A")
    diff = ("diff", "--cached", "--no-renames", "--no-ext-diff", "--no-textconv")
    n = check(lane, git(name, *diff, "--raw", "-z"), git(name, *diff, "--numstat"), git(name, *diff), title + body)
    git(name, "-c", f"user.name={os.environ.get('BOT_DISPLAY_NAME') or 'IP Bot'}",
        "-c", f"user.email={os.environ.get('GIT_AUTHOR_EMAIL') or 'bot@example.com'}", "commit", "-q", "-m", title)
    sha = git(name, "rev-parse", "HEAD").strip()
    branch = f"agent/{ticket}-{sha[:10]}"
    git(name, "push", "-q", REMOTE.format(repo), f"HEAD:refs/heads/{branch}", token=token)
    num = gh(token, repo, "/pulls", {"title": title, "body": body.strip(), "head": branch, "base": lane["base"], "draft": draft})["number"]
    pr = gh(token, repo, f"/pulls/{num}")  # the receipt: what GitHub has, not what we sent
    if pr["state"] != "open" or pr["head"]["sha"] != sha or pr["base"]["ref"] != lane["base"] or pr["draft"] is not draft:
        raise RuntimeError(f"pull request {num} does not read back as sent")
    return f"{pr['html_url']} ({n} file(s){', draft' if draft else ''}). Its checks have not run yet"


def main(a):
    known = lanes()
    if a == ["list"]:
        return "\n".join(f"{n}: {x['repo']} ({x['base']})" for n, x in known.items()) or "no submodules are set up for this agent"
    if len(a) < 2 or a[0] not in ("open", "status", "ship") or len(a) != (3 if a[0] == "ship" else 2):
        raise SystemExit("usage: code-pr list | open NAME | status NAME | ship NAME \"PR title\" (body on stdin)")
    if a[1] not in known:
        raise Refused(f"{a[1]} is not one of: {', '.join(known) or 'none set up'}")
    lane = known[a[1]]
    if a[0] == "open":
        return open_(lane)
    if a[0] == "status":
        if not os.path.isdir(f"{GITDIRS}/{lane['name']}"):
            raise Refused(f"nothing is checked out; run: code-pr open {lane['name']}")
        return git(lane["name"], "status", "--short") or "no changes"
    return ship(lane, a[2], sys.stdin.read())


if __name__ == "__main__":
    try:
        print(main(sys.argv[1:]))
    except Refused as e:
        print(f"refused: {e}", file=sys.stderr)
        sys.exit(3)
