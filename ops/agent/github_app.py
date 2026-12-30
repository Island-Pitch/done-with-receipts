#!/usr/bin/env python3
"""One GitHub login per agent, able to reach its own client's repositories and nothing else.

Set up (once per client; an organization owner clicks Create, then Install):
  AWS_PROFILE=... github_app.py setup --repo ORG/REPO [--repo ORG/REPO2] --name APP-NAME --prefix /client/ip-bot --account AWS_ACCOUNT_ID
Safe to re-run: it never makes a second app, and always ends by checking the login.

Run time: token(app_id, private_key, repos, only) returns a one-hour token that reaches `only`. It
refuses unless the login reaches exactly `repos`, so a widened install stops the agent instead of leaking.
"""
import argparse
import base64
import html
import http.server
import json
import os
import secrets
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.github.com"
# No "workflows": GitHub itself then refuses any push that edits .github/workflows.
PERMISSIONS = {"contents": "write", "pull_requests": "write", "metadata": "read"}


class Refused(Exception):
    pass


def call(bearer, method, path, body=None):
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "ticket-agent"}
    if bearer:
        headers["Authorization"] = f"Bearer {bearer}"
    req = urllib.request.Request(API + path, method=method, headers=headers,
                                 data=None if body is None else json.dumps(body).encode())
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=")


def app_jwt(app_id, key):
    now = int(time.time())
    msg = b64(b'{"alg":"RS256","typ":"JWT"}') + b"." + b64(json.dumps({"iat": now - 60, "exp": now + 540, "iss": str(app_id)}).encode())
    r, w = os.pipe()  # the key goes through a pipe: never on disk, never in a process list
    fds = "/proc/self/fd" if os.path.isdir("/proc/self/fd") else "/dev/fd"  # Lambda has no /dev/fd; macOS has no /proc
    try:
        os.write(w, key.strip().encode() + b"\n")
        os.close(w)
        sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f"{fds}/{r}"], input=msg, pass_fds=(r,),
                             capture_output=True, timeout=20)
    finally:
        os.close(r)
    if sig.returncode or not sig.stdout:
        raise RuntimeError("could not sign with the app's private key")
    return (msg + b"." + b64(sig.stdout)).decode()


def token(app_id, key, repos, only=None):
    """`only` narrows the token to one of `repos`."""
    jwt = app_jwt(app_id, key)
    installs = call(jwt, "GET", "/app/installations?per_page=100")
    if len(installs) != 1:
        raise Refused(f"the app is installed in {len(installs)} places, expected 1")
    if installs[0]["repository_selection"] != "selected":
        raise Refused(f"the app can reach every repository; limit it to {repos}: {installs[0]['html_url']}")

    def mint(body, expected):
        t = call(jwt, "POST", f"/app/installations/{installs[0]['id']}/access_tokens", body)
        if t["permissions"] != PERMISSIONS:
            raise Refused(f"the app's permissions are {t['permissions']}, expected {PERMISSIONS}")
        seen = call(t["token"], "GET", "/installation/repositories?per_page=100")
        names = [r["full_name"] for r in seen["repositories"]]
        if seen["total_count"] != len(expected) or {n.lower() for n in names} != {r.lower() for r in expected}:
            raise Refused(f"the app can reach {names}, expected exactly {expected}: {installs[0]['html_url']}")
        return t["token"]

    whole = mint({}, repos)
    return mint({"repositories": [only.split("/")[1]]}, [only]) if only else whole


# ---- setup, on a person's machine

def run(*cmd, stdin=None):
    p = subprocess.run(cmd, input=stdin, capture_output=True, text=True)
    if p.returncode:
        raise RuntimeError(f"{' '.join(cmd[:3])}: {p.stderr.strip()[-300:]}")
    return p.stdout.strip()


def read(name):
    try:
        return run("aws", "ssm", "get-parameter", "--name", name, "--with-decryption", "--query", "Parameter.Value", "--output", "text")
    except RuntimeError as e:
        if "ParameterNotFound" in str(e):
            return None
        raise


def store(name, value):  # no Overwrite: replacing a working key is a separate, deliberate act
    # Not --cli-input-json: the AWS CLI rejects that from stdin as "Invalid JSON".
    run("aws", "ssm", "put-parameter", "--name", name, "--type", "SecureString", "--value", "file:///dev/stdin", stdin=value)


def check_store(prefix):
    """Save, read back and remove a dummy the size of a key. GitHub shows the real one once, so find out first."""
    name, dummy = f"{prefix}/github/setup-check-{secrets.token_hex(4)}", "\n".join(["not a key".ljust(64, "-")] * 27)
    store(name, dummy)
    try:
        if read(name) != dummy:
            raise SystemExit("the secret store does not read back what was saved")
    finally:
        run("aws", "ssm", "delete-parameter", "--name", name)


def create(a, org_id, repo_ids):
    """Serve one local page that sends the app's settings to GitHub, and catch the key GitHub sends back."""
    org, state, done, out = a.repo[0].split("/")[0], secrets.token_urlsafe(24), threading.Event(), {}

    class Page(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):  # the callback address holds a one-time code
            pass

        def do_GET(self):
            url = urllib.parse.urlparse(self.path)
            q = urllib.parse.parse_qs(url.query)
            if url.path == "/":
                manifest = {"name": a.name, "url": f"https://github.com/{a.repo[0]}", "public": False, "default_events": [],
                            "redirect_url": f"http://127.0.0.1:{self.server.server_port}/created",
                            "default_permissions": PERMISSIONS}
                every = html.escape(", ".join(a.repo))
                short = html.escape(", ".join(r.split("/")[1] for r in a.repo))
                body = (f"<meta charset=utf-8><title>{html.escape(a.name)}</title><body style='font:16px system-ui;max-width:36em;margin:4em auto'>"
                        f"<h1>Create {html.escape(a.name)}</h1><p>A GitHub login for one agent, for <b>{every}</b> only. It can read code, push "
                        "branches and open pull requests.</p><ol><li>Press the button, then <b>Create GitHub App</b>.<li>On the next page choose "
                        f"<b>Only select repositories</b>, pick exactly <b>{short}</b>, then <b>Install</b>.</ol>"
                        f"<form method=post action='https://github.com/organizations/{org}/settings/apps/new?state={state}'>"
                        f"<input type=hidden name=manifest value='{html.escape(json.dumps(manifest))}'><button style='font:inherit;padding:.5em 1em'>Continue to GitHub</button></form>")
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.end_headers()
                return self.wfile.write(body.encode())
            if url.path != "/created" or q.get("state") != [state] or done.is_set():
                return self.send_error(404)
            try:
                app = call(None, "POST", f"/app-manifests/{urllib.parse.quote(q['code'][0], safe='')}/conversions")
                # Straight to the store: GitHub shows this key once.
                store(f"{a.prefix}/github/app-private-key", app["pem"])
                store(f"{a.prefix}/github/app-id", str(app["id"]))
                self.send_response(302)
                self.send_header("Location", f"https://github.com/apps/{app['slug']}/installations/new/permissions?"
                                 f"suggested_target_id={org_id}" + "".join(f"&repository_ids[]={i}" for i in repo_ids))
                self.end_headers()
            except Exception as e:
                out["error"] = e
                self.send_error(500, "Setup failed; see the terminal")
            done.set()

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    page = f"http://127.0.0.1:{srv.server_port}/"
    print(f"Open {page} as an owner of {org}", flush=True)
    if not a.no_open:
        try:
            subprocess.run(["open" if sys.platform == "darwin" else "xdg-open", page], check=False)
        except FileNotFoundError:
            pass  # URL is already printed; keep waiting for the callback
    ok = done.wait(a.wait * 60)
    time.sleep(1)
    srv.shutdown()
    if not ok:
        raise RuntimeError("nobody finished the page in time; nothing was created. Run it again")
    if "error" in out:
        raise out["error"]
    print("app created, key stored; waiting for Install", flush=True)


def setup(a):
    if run("aws", "sts", "get-caller-identity", "--query", "Account", "--output", "text") != a.account:
        raise SystemExit("wrong AWS account")
    names = [f"{a.prefix}/github/{n}" for n in ("app-id", "app-private-key")]
    have = [read(n) for n in names]
    repos_name = f"{a.prefix}/github/repos"
    stored = read(repos_name)
    if all(have) and stored and set(a.repo) < set(stored.split(",")):
        a.repo = stored.split(",")  # a deploy names one repository; the login was made for these
    if any(have) and not all(have):
        raise SystemExit(f"only one of {names} is stored. Delete the app on GitHub and the leftover parameter, then run again")
    if not any(have):
        found = [json.loads(run("gh", "api", f"repos/{r}")) for r in a.repo]
        check_store(a.prefix)
        create(a, found[0]["owner"]["id"], [r["id"] for r in found])
        have = [read(n) for n in names]
    end = time.time() + a.wait * 60
    while True:
        try:
            token(*have, a.repo)
            break
        except Refused as e:
            if "installed in 0" not in str(e) or time.time() > end:
                raise SystemExit(f"NOT READY: {e}")
        time.sleep(5)
    # The runner mints against this exact list; a missing list would make a
    # multi-repo login look like a widened install.
    repos_value = ",".join(a.repo)
    if stored != repos_value:
        run("aws", "ssm", "put-parameter", "--name", repos_name, "--type", "SecureString",
            "--value", "file:///dev/stdin", "--overwrite", stdin=repos_value)
    print(f"ok: this login reaches {', '.join(a.repo)} and nothing else. Stored under {a.prefix}/github/")


def selftest():
    global call
    pem = subprocess.run(["openssl", "genrsa", "2048"], capture_output=True, text=True, check=True).stdout
    head, body, sig = app_jwt(7, pem).split(".")
    pub = subprocess.run(["openssl", "rsa", "-pubout"], input=pem, capture_output=True, text=True, check=True).stdout
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        open(d + "/pub", "w").write(pub)
        open(d + "/sig", "wb").write(base64.urlsafe_b64decode(sig + "=="))
        assert subprocess.run(["openssl", "dgst", "-sha256", "-verify", d + "/pub", "-signature", d + "/sig"],
                              input=f"{head}.{body}".encode(), capture_output=True).returncode == 0
    real = call

    def world(repos=("o/mine",), selection="selected", installs=1, perms=PERMISSIONS):
        def fake(bearer, method, path, body=None):
            if path.startswith("/app/installations?"):
                return [{"id": 1, "repository_selection": selection, "html_url": "u"}] * installs
            if path.endswith("/access_tokens"):
                return {"token": "one" if body else "t", "permissions": perms}
            got = repos[:1] if bearer == "one" else repos
            return {"total_count": len(got), "repositories": [{"full_name": r} for r in got]}
        return fake

    call = world()
    assert token(7, pem, ["o/mine"]) == "t"
    for bad in (dict(repos=("o/mine", "o/other")), dict(repos=("o/other",)), dict(repos=()), dict(selection="all"), dict(installs=0),
                dict(installs=2), dict(perms=PERMISSIONS | {"workflows": "write"}), dict(perms={"contents": "read"})):
        call = world(**bad)
        try:
            token(7, pem, ["o/mine"])
        except Refused:
            continue
        raise AssertionError(f"not refused: {bad}")
    call = world(repos=("o/mine", "o/other"))
    assert token(7, pem, ["o/other", "o/mine"], only="o/mine") == "one"
    call = real
    print("github_app selftest: ok (8 refused, 2 allowed, signature verified)")


if __name__ == "__main__":
    if sys.argv[1:] == ["selftest"]:
        selftest()
        sys.exit()
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["setup"])
    p.add_argument("--repo", required=True, action="append", help="repeat for each repository the app may reach")
    p.add_argument("--name", required=True, help="unique across GitHub, 34 characters at most")
    p.add_argument("--prefix", required=True)
    p.add_argument("--account", required=True, help="the AWS account that must hold the key")
    p.add_argument("--wait", type=int, default=30, help="minutes to wait for each click")
    p.add_argument("--no-open", action="store_true")
    a = p.parse_args()
    if len(a.name) > 34:
        p.error("--name is longer than 34 characters")
    a.prefix = a.prefix.rstrip("/")
    setup(a)
