#!/usr/bin/env python3
"""A small in-memory stand-in for Jira Service Management. 127.0.0.1 only.

Used by `make demo` and by the Jira adapter's conformance test. It copies the
behaviour this repo is built around: a search with bad credentials answers
HTTP 200 and an EMPTY list, not a 401. Everything else with bad credentials is
a 404, which is also what real Jira says when you may not see an issue.

    mock-jira.py PORTFILE    # writes the chosen port to PORTFILE, serves forever
"""
import base64, json, re, sys
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

GOOD = "Basic " + base64.b64encode(b"demo@example.com:demo-token").decode()
BOT = {"accountId": "demo-bot", "displayName": "IP Bot"}
CLIENT = {"accountId": "client-1", "displayName": "A Client"}
PF = "customfield_10001"   # request participants
FLOW = {"Waiting for support": ["In progress", "Waiting for customer"],
        "In progress": ["Waiting for customer", "Resolved", "Waiting for support"],
        "Waiting for customer": ["Waiting for support", "Resolved"],
        "Resolved": ["Waiting for support"], "Open": ["In progress"]}


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000+0000")


def issue(key, typ, summary, status, assignee, desc=""):
    return {"key": key, "comments": [], "links": [], "remote": {}, "fields": {
        "summary": summary, "issuetype": {"name": typ}, "project": {"key": key.split("-")[0]},
        "status": {"name": status}, "assignee": assignee, "reporter": CLIENT, PF: [CLIENT],
        "description": {"type": "doc", "version": 1, "content": [
            {"type": "paragraph", "content": [{"type": "text", "text": desc}]}]},
        "created": now(), "updated": now()}}


DB = {"DESK-1": issue("DESK-1", "Routine Update", "[Routine Update] swap the banner",
                      "Waiting for support", BOT, "Please swap the homepage banner.")}


def view(i):
    f = dict(i["fields"]); f["issuelinks"] = i["links"]
    return {"key": i["key"], "fields": f}


def adf_text(b):
    return " ".join(c.get("text", "") for p in b.get("content", []) for c in p.get("content", []))


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, obj=None):
        b = b"" if obj is None else json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")

    def route(self, m):
        u = urlparse(self.path); p, q = u.path, parse_qs(u.query)
        authed = self.headers.get("Authorization") == GOOD
        if p == "/rest/api/3/search/jql":
            if not authed:
                return self.send(200, {"issues": []})      # the trap, faithfully
            jql = q.get("jql", [""])[0]
            rows = list(DB.values())
            pm = re.search(r"project = (\w+)", jql)
            rows = [i for i in rows if not pm or i["key"].startswith(pm.group(1) + "-")]
            if "currentUser()" in jql:
                rows = [i for i in rows if i["fields"]["assignee"] == BOT]
            sm = re.search(r"status IN \(([^)]*)\)", jql)
            if sm:
                want = {s.strip().strip('"').lower() for s in sm.group(1).split(",")}
                rows = [i for i in rows if i["fields"]["status"]["name"].lower() in want]
            dm = re.search(r"updated >= -(\d+)d", jql)
            if dm:
                cut = (datetime.now(timezone.utc) - timedelta(days=int(dm.group(1)))).strftime("%Y-%m-%dT%H:%M:%S")
                rows = [i for i in rows if i["fields"]["updated"] >= cut]
            return self.send(200, {"issues": [view(i) for i in rows][: int(q.get("maxResults", ["50"])[0])]})
        if not authed:
            return self.send(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})
        if p == "/rest/api/3/myself":
            return self.send(200, BOT)
        if p == "/rest/api/3/field":
            return self.send(200, [{"id": PF, "name": "Request participants"}])
        if p == "/rest/api/3/issue" and m == "POST":
            f = self.body()["fields"]; proj = f["project"]["key"]
            n = 1 + sum(1 for k in DB if k.startswith(proj + "-"))
            key = f"{proj}-{n}"
            DB[key] = issue(key, f["issuetype"]["name"], f["summary"], "Open", None, adf_text(f["description"]))
            return self.send(201, {"key": key})
        if p == "/rest/api/3/issueLink" and m == "POST":
            b = self.body(); i_, o_ = b["inwardIssue"]["key"], b["outwardIssue"]["key"]
            if i_ not in DB or o_ not in DB:
                return self.send(404)
            DB[o_]["links"].append({"type": {"name": b["type"]["name"]}, "inwardIssue": {"key": i_}})
            DB[i_]["links"].append({"type": {"name": b["type"]["name"]}, "outwardIssue": {"key": o_}})
            return self.send(201)
        mm = re.match(r"^/rest/(api/3/issue|servicedeskapi/request)/([A-Z]+-\d+)(/[a-z]+)?$", p)
        if not mm or mm.group(2) not in DB:
            return self.send(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})
        i, sub = DB[mm.group(2)], mm.group(3) or ""
        sd = mm.group(1).startswith("servicedesk")
        if sub == "" and m == "GET":
            return self.send(200, view(i))
        if sub == "/comment" and m == "GET":
            return self.send(200, {"comments": i["comments"]})
        if sub == "/comment" and m == "POST":
            b = self.body()
            if sd and not i["key"].startswith("DESK-"):
                return self.send(404, {"errorMessage": "The service project you are trying to view does not exist."})
            body = b["body"] if sd else adf_text(b["body"])
            internal = sd and not b.get("public", False)
            i["comments"].append({"author": BOT, "created": now(), "properties": [
                {"key": "sd.public.comment", "value": {"internal": internal}}],
                "body": {"type": "doc", "version": 1, "content": [{"type": "paragraph", "content": [
                    {"type": "text", "text": body}]}]}})
            i["fields"]["updated"] = now()
            return self.send(201)
        if sub == "/participant":
            return self.send(200, {"values": i["fields"][PF]})
        if sub == "/transitions" and m == "GET":
            return self.send(200, {"transitions": [{"id": str(10 + n), "name": f"Move to {s}", "to": {"name": s}}
                                                   for n, s in enumerate(FLOW.get(i["fields"]["status"]["name"], []))]})
        if sub == "/transitions" and m == "POST":
            tid = int(self.body()["transition"]["id"]) - 10
            nxt = FLOW.get(i["fields"]["status"]["name"], [])
            if not 0 <= tid < len(nxt):
                return self.send(400, {"errorMessages": ["Transition id is not valid"]})
            i["fields"]["status"] = {"name": nxt[tid]}; i["fields"]["updated"] = now()
            return self.send(204)
        if sub == "/assignee" and m == "PUT":
            acct = self.body().get("accountId")
            i["fields"]["assignee"] = BOT if acct == BOT["accountId"] else {"accountId": acct}
            return self.send(204)
        if sub == "/remotelink" and m == "POST":
            b = self.body(); new = b["globalId"] not in i["remote"]
            i["remote"][b["globalId"]] = b["object"]
            return self.send(201 if new else 200, {"id": 1})
        return self.send(404)

    def do_GET(self):  self.route("GET")
    def do_POST(self): self.route("POST")
    def do_PUT(self):  self.route("PUT")


if __name__ == "__main__":
    srv = HTTPServer(("127.0.0.1", 0), H)
    open(sys.argv[1], "w").write(str(srv.server_port))
    srv.serve_forever()
