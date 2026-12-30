#!/usr/bin/env python3
"""code_pr.py against real git repositories on disk and a stand-in GitHub. No network."""
import os
import subprocess
import tempfile
from unittest import mock

import code_pr as c

TMP = os.path.realpath(tempfile.mkdtemp())
c.TREES, c.GITDIRS, c.REMOTE = f"{TMP}/code", f"{TMP}/git", TMP + "/{}.git"
APP = {"name": "app", "repo": "org/app", "base": "dev", "may_change": r"src/.+\.ts"}
API = {"name": "api", "repo": "org/api", "base": "main", "may_change": r"lib/.+\.py", "draft": True}
prs = {}


def sh(*a, cwd=None):
    return subprocess.run(a, cwd=cwd, check=True, capture_output=True, text=True).stdout


for x, f in ((APP, "src/a.ts"), (API, "lib/a.py")):
    seed = f"{TMP}/seed-{x['name']}"
    os.makedirs(os.path.dirname(f"{seed}/{f}"))
    open(f"{seed}/{f}", "w").write("one\n")
    sh("git", "init", "-q", "-b", x["base"], seed)
    sh("git", "add", "-A", cwd=seed)
    sh("git", "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "seed", cwd=seed)
    sh("git", "clone", "-q", "--bare", seed, f"{TMP}/{x['repo']}.git")


def gh(token, repo, path, body=None):
    assert token == "t"
    if body:
        sha = sh("git", "rev-parse", body["head"], cwd=f"{TMP}/{repo}.git").strip()
        prs[repo] = {"number": 1, "state": "open", "head": {"ref": body["head"], "sha": sha}, "base": {"ref": body["base"]},
                     "draft": body["draft"], "html_url": f"https://example.test/{repo}/1"}
        return prs[repo]
    return prs[repo] if path.startswith("/pulls/") else [prs[repo]] if repo in prs else []


def refused(why, fn, *a):
    try:
        fn(*a)
    except c.Refused as e:
        assert why in str(e), (why, str(e))
    else:
        raise AssertionError(f"should refuse: {why}")


def write(lane, path, text):
    p = f"{c.TREES}/{lane['name']}/{path}"
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "w").write(text)


env = {"GITHUB_TOKEN": "t", "GITHUB_TOKEN_PROVED_FOR": "org/wiki", "TICKET": "X-1", "BOT_DISPLAY_NAME": "", "GIT_AUTHOR_EMAIL": ""}
with mock.patch.dict(os.environ, env), mock.patch.object(c, "gh", gh), mock.patch.object(c, "lanes", lambda: {"app": APP, "api": API}):
    assert c.client_repos("org/wiki") == ["org/wiki", "org/app", "org/api"]
    refused("not one of", c.main, ["open", "other"])
    refused("nothing is checked out", c.ship, APP, "t", "b")
    for path, text in {"src/a.js": "x", ".github/workflows/x.ts": "x", "src/.env.ts": "x", "src/vite.config.ts": "x",
                       "src/k.ts": "AKIA" + "A" * 16, "src/big.ts": "x\n" * 601}.items():
        c.open_(APP)
        write(APP, path, text)
        refused("", c.ship, APP, "t", "b")
    c.open_(APP)
    refused("no files", c.ship, APP, "t", "b")
    os.remove(f"{c.TREES}/app/src/a.ts")
    refused("deletes", c.ship, APP, "t", "b")
    c.open_(APP)
    os.remove(f"{c.TREES}/app/src/a.ts")
    os.symlink("/etc/passwd", f"{c.TREES}/app/src/a.ts")
    refused("file type", c.ship, APP, "t", "b")
    assert not prs
    # one ticket, a fix in each of two submodules
    for x, f in ((APP, "src/a.ts"), (API, "lib/a.py")):
        c.open_(x)
        write(x, f, "two\n")
        assert f in c.main(["status", x["name"]])
        assert "example.test" in c.ship(x, "Fix it (X-1)", "Why")
        bare = f"{TMP}/{x['repo']}.git"
        assert sh("git", "show", f"{prs[x['repo']]['head']['ref']}:{f}", cwd=bare) == "two\n"
        assert sh("git", "show", f"{x['base']}:{f}", cwd=bare) == "one\n"  # the base branch is untouched
        assert prs[x["repo"]]["draft"] is bool(x.get("draft"))
        refused("already an open", c.ship, x, "t", "b")
    with mock.patch.dict(os.environ, GITHUB_TOKEN_PROVED_FOR=""):
        refused("no GitHub login of its own", c.open_, APP)
assert isinstance(c.lanes(), dict)  # the real file parses
sh("rm", "-rf", TMP)
print("code-pr: ok")
