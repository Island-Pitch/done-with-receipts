#!/usr/bin/env python3
"""A small in-memory stand-in for HubSpot Service. 127.0.0.1 only.

Written from HubSpot's 2026-09 API docs, not from a live account. It is strict
where the docs are (required fields, owner id vs user id) and it sets the traps
the adapter must survive: pages of two, a thread list that also returns ANOTHER
customer's thread, a ticket with no thread, and one in a pipeline that isn't ours.

    mock-hubspot.py PORTFILE    # writes the chosen port to PORTFILE, serves forever
"""
import json, re, sys
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

USERS = {"501": "9001", "502": "9002"}       # user id -> owner id
STAGES = {"0": ["New", "Waiting on contact", "Waiting on us", "Closed"], "7": ["Backlog", "Shipped"],
          "9": ["Private"]}
clock = datetime.now(timezone.utc) - timedelta(minutes=5)


def now():
    global clock
    clock += timedelta(milliseconds=7)
    return clock.strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


def ticket(pipe, name, **p):
    return {"subject": name, "content": "Please swap it.", "hs_pipeline": pipe,
            "hs_pipeline_stage": f"{pipe}0", "hubspot_owner_id": None, "hs_ticket_category": None,
            "createdate": now(), "hs_lastmodifieddate": now(), **p}


def msg(thread, sender, text, **m):
    M[thread].append({"id": f"m{sum(map(len, M.values()))}", "type": "MESSAGE", "text": text, "createdAt": now(),
                      "createdBy": sender, "senders": [{"actorId": sender}], "truncationStatus": "NOT_TRUNCATED",
                      "channelId": "1002", "channelAccountId": "77", **m})
    return M[thread][-1]


def client(n):
    return {"direction": "INCOMING", "subject": "Banner", "senders": [{"actorId": f"V-{n}", "name": f"Client {n}",
            "deliveryIdentifier": {"type": "HS_EMAIL_ADDRESS", "value": f"client{n}@example.com"}}]}


T = {"10000000001": ticket("0", "swap the banner"), "10000000002": ticket("0", "Phone call: call me back"),
     "10000000003": ticket("9", "not this desk's business"), "10000000004": ticket("0", "two people wrote in")}
N, LINKS = {}, {("10000000001", "contacts"): ["301"], ("10000000002", "calls"): ["30000000001"]}
CALLS = {"30000000001": {"hs_call_title": "Answered: A Client", "hs_call_direction": "INBOUND", "hubspot_owner_id": "9001",
                         "hs_call_body": "Wants the <b>banner</b> back.<br>Call after 3.", "hs_createdate": now()}}
M = {"t1": [], "t2": [], "t3": []}
THREAD_OF = {"t1": "10000000001", "t2": "10000000009", "t3": "10000000004"}      # t2 is somebody else's
msg("t1", "S-hubspot", "Welcome!", type="WELCOME_MESSAGE")
msg("t1", "V-301", "Please swap", truncationStatus="TRUNCATED", **client(301))
msg("t1", "A-502", "on it", type="COMMENT")
msg("t2", "V-399", "SOMEBODY ELSE", **client(399))
# Same second, and HubSpot drops a zero fraction: 302 wrote last, but "39Z" > "39.5Z" as text.
msg("t3", "V-301", "first", **{**client(301), "createdAt": "2026-01-01T00:00:39Z"})
msg("t3", "V-302", "second", **{**client(302), "createdAt": "2026-01-01T00:00:39.500Z"})


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, obj=None):
        b = json.dumps(obj or {}).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def page(self, rows, q):
        at = int(q.get("after", ["0"])[0])
        r = {"results": rows[at:at + 2]}
        if at + 2 < len(rows):
            r["paging"] = {"next": {"after": str(at + 2)}}
        return self.send(200, r)

    def route(self, m):
        u = urlparse(self.path); p, q = u.path, parse_qs(u.query)
        b = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        if self.headers.get("Authorization") != "Bearer demo-token":
            return self.send(401, {"category": "INVALID_AUTHENTICATION"})
        props = b.get("properties") or {}
        if isinstance(props, dict) and props.get("hubspot_owner_id") not in (None, *USERS.values()):
            return self.send(400, {"message": "hubspot_owner_id is not a valid owner"})
        if x := re.fullmatch(r"/crm/owners/2026-09/(\d+)", p):
            by_user = q.get("idProperty") == ["userId"]
            for user, owner in USERS.items():
                if x[1] == (user if by_user else owner):
                    return self.send(200, {"id": owner, "userId": int(user)})
        if (x := re.fullmatch(r"/crm/pipelines/2026-09/tickets/(\d+)", p)) and x[1] in STAGES:
            return self.send(200, {"stages": [{"id": f"{x[1]}{i}", "label": s, "displayOrder": i}
                                              for i, s in reversed(list(enumerate(STAGES[x[1]])))]})
        if p == "/crm/objects/2026-09/tickets/search":
            rows = [{"id": i, "properties": t} for i, t in T.items()]
            for f in b["filterGroups"][0]["filters"]:
                def hit(t, f=f):
                    v = t[f["propertyName"]]
                    if f["operator"] == "GTE":
                        return datetime.fromisoformat(v.replace("Z", "+00:00")).timestamp() * 1000 >= int(f["value"])
                    return v in f["values"] if f["operator"] == "IN" else v == f["value"]
                rows = [r for r in rows if hit(r["properties"])]
            s = b["sorts"][0]
            rows.sort(key=lambda r: r["properties"][s["propertyName"]], reverse=s["direction"] == "DESCENDING")
            return self.send(200, {"total": len(rows), "results": rows[:b["limit"]]})
        if x := re.fullmatch(r"/crm/objects/2026-09/(notes|calls)/batch/read", p):
            rows = N if x[1] == "notes" else CALLS      # only what was asked for comes back, as in HubSpot
            return self.send(200, {"results": [{"id": i["id"], "properties": {k: rows[i["id"]].get(k) for k in b["properties"]}}
                                               for i in b["inputs"]]})
        if m == "POST" and (x := re.fullmatch(r"/crm/objects/2026-09/(notes|tickets)", p)):
            kind, a = x[1], b["associations"][0]
            want, need = (228, "hs_timestamp") if kind == "notes" else (452, "hs_pipeline_stage")
            if a["types"][0]["associationTypeId"] != want or a["to"]["id"] not in T or not props.get(need):
                return self.send(400, {"message": f"bad association or missing {need}"})
            new = str(20000000000 + len(N) + len(T))
            if kind == "notes":
                N[new] = {**props, "hs_createdate": now()}
            else:
                T[new] = ticket(props["hs_pipeline"], props["subject"], **props)
            LINKS.setdefault((a["to"]["id"], kind), []).append(new)
            return self.send(201, {"id": new})
        if (x := re.fullmatch(r"/crm/objects/2026-09/tickets/(\d+)(?:/associations/(\w+))?", p)) and x[1] in T:
            if x[2]:
                return self.page([{"toObjectId": int(i)} for i in LINKS.get((x[1], x[2]), [])], q)
            if m == "PATCH":
                T[x[1]].update(props, hs_lastmodifieddate=now())
            return self.send(200, {"id": x[1], "properties": T[x[1]]})
        if p == "/conversations/conversations/2026-09/threads":
            return self.page([{"id": t, "threadAssociations": {"associatedTicketId": k}}
                              for t, k in THREAD_OF.items()], q)
        x = re.fullmatch(r"/conversations/conversations/2026-09/threads/(\w+)/messages(?:/(\w+))?(/original-content)?", p)
        if x and x[1] in M:
            if x[2]:
                one = next(i for i in M[x[1]] if i["id"] == x[2])
                return self.send(200, {"text": one["text"] + ", in full"} if x[3] else one)
            if m == "GET":
                return self.page(M[x[1]], q)
            missing = {"attachments", "channelAccountId", "channelId", "recipients", "senderActorId", "text"} - set(b)
            if missing or b["senderActorId"][2:] not in USERS or not b["recipients"][0].get("deliveryIdentifiers"):
                return self.send(400, {"message": f"missing {sorted(missing)} or a bad sender or recipient"})
            # createdBy is the app, as for any API call; the sender is the user.
            return self.send(201, msg(x[1], "I-1", b["text"], direction="OUTGOING", recipients=b["recipients"],
                                      subject=b.get("subject"), senders=[{"actorId": b["senderActorId"]}],
                                      status={"statusType": "FAILED" if "BOUNCE" in b["text"] else "SENT"}))
        return self.send(404, {"category": "OBJECT_NOT_FOUND"})

    def do_GET(self):   self.route("GET")
    def do_POST(self):  self.route("POST")
    def do_PATCH(self): self.route("PATCH")


if __name__ == "__main__":
    srv = HTTPServer(("127.0.0.1", 0), H)
    open(sys.argv[1], "w").write(str(srv.server_port))
    srv.serve_forever()
