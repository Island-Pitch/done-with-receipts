#!/usr/bin/env python3
"""Which GitHub credential does a run get? No network, no cloud.

Runs the credential block of lambda-run.sh against a stand-in secret store. The rule: once a client has its own
login, or it can't be read, the shared token (which may reach other clients) never reaches the run.
"""
import contextlib
import io
import os
import subprocess
import sys
import types
from unittest import mock

import code_pr

HERE = os.path.dirname(os.path.abspath(__file__))
src = open(f"{HERE}/lambda-run.sh").read()
block = src[src.index("import boto3, os, sys\np = os.environ"):]
block = block[:block.index("\nPY\n")]


def listed(repos):
    return mock.patch.object(code_pr, "lanes", lambda: {r: {"repo": r} for r in repos})


def go(have, repo="o/r", wide=False, unreadable=False, submodules=()):
    """(the GitHub lines exported to the run, warnings)"""
    class Store:
        def get_parameters(self, Names, WithDecryption):
            if unreadable and any(n.endswith("/app-id") for n in Names):
                raise RuntimeError("throttled")
            return {"Parameters": [{"Name": n, "Value": "v-" + n.split("/")[-1]} for n in Names
                                   if "/github/" not in n or n.split("/")[-1] in have]}

    def token(app_id, key, allowed):
        if wide:
            raise RuntimeError("reaches another repository")
        return "minted-for-" + "+".join(allowed)

    out, err = io.StringIO(), io.StringIO()
    fakes = {"boto3": types.SimpleNamespace(client=lambda *a, **k: Store()), "github_app": types.SimpleNamespace(token=token)}
    with mock.patch.dict(sys.modules, fakes), listed(submodules), mock.patch.dict(os.environ, SECRET_PREFIX="/c", AGENT_GITHUB_REPO=repo), \
            contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        exec(block, {})
    assert "private-key" not in out.getvalue(), "the private key reached the environment"
    return [x for x in out.getvalue().splitlines() if "GITHUB" in x], err.getvalue()


APP = ("app-id", "app-private-key")
SHARED = APP + ("token",)
OWN = ["export GITHUB_TOKEN_PROVED_FOR='o/r'", "export GITHUB_TOKEN='minted-for-o/r'"]


def app_name(**env):
    clean = {k: v for k, v in os.environ.items() if k not in ("GITHUB_APP_NAME", "GITHUB_ORG", "AGENT_GITHUB_REPO", "AGENT_NAME")}
    return subprocess.run(["bash", "-c", f'. "{HERE}/config.sh"; printf %s "$GITHUB_APP_NAME"'], env=clean | env,
                          capture_output=True, text=True, check=True).stdout


def opener():
    """Setup on a machine with no browser still prints the address and waits."""
    import github_app
    args = types.SimpleNamespace(name="n", repo=["o/r"], prefix="/c", no_open=False, wait=0, account="o")
    said = io.StringIO()
    with mock.patch.object(github_app.subprocess, "run", side_effect=FileNotFoundError("xdg-open")), contextlib.redirect_stdout(said):
        try:
            github_app.create(args, 1, [1])
        except RuntimeError as e:
            assert "nobody finished" in str(e)  # it waited; nobody clicked
    assert "Open http://127.0.0.1:" in said.getvalue()


def deploy_checks_all():
    """deploy-lambda.sh names the wiki repository; the check covers the submodules too."""
    import github_app
    args = types.SimpleNamespace(name="n", repo=["o/r"], prefix="/c", no_open=True, wait=0, account="1")
    checked = []
    with mock.patch.object(github_app, "read", lambda n: "x"), mock.patch.object(github_app, "run", return_value="1"), listed(["o/app", "o/api"]), \
            mock.patch.object(github_app, "token", lambda i, k, repos: checked.append(repos)), contextlib.redirect_stdout(io.StringIO()):
        github_app.setup(args)
    return checked == [["o/r", "o/app", "o/api"]]


CASES = {
    "own login": lambda: go(SHARED)[0] == OWN,
    "too wide: refused, no fallback": lambda: go(SHARED, wide=True)[0] == [],
    "store unreadable: no fallback": lambda: go(SHARED, unreadable=True)[0] == [],
    "half-stored login: no fallback": lambda: go(("app-id", "token"))[0] == [],
    "blank repository: no fallback": lambda: go(SHARED, repo="")[0] == [],
    "wiki and two submodules": lambda: go(SHARED, submodules=["o/app", "o/api"])[0][1] == "export GITHUB_TOKEN='minted-for-o/r+o/app+o/api'",
    "no login of its own: shared token": lambda: go(("token",))[0] == ["export GITHUB_TOKEN='v-token'"],
    "nothing stored": lambda: go(())[0] == [],
    "app names differ by client": lambda: app_name(AGENT_GITHUB_REPO="acme/x") != app_name(AGENT_GITHUB_REPO="globex/x"),
    "a deploy checks the submodules too": deploy_checks_all,
    "no browser": lambda: opener() is None,
}

if __name__ == "__main__":
    bad = []
    for name, check in CASES.items():
        try:
            ok = check()
        except Exception as e:  # report every case, not only the first
            ok, name = False, f"{name} ({type(e).__name__}: {e})"
        if not ok:
            bad.append(name)
    print("github login: " + (f"FAILED {bad}" if bad else f"ok ({len(CASES)} cases)"))
    sys.exit(bool(bad))
