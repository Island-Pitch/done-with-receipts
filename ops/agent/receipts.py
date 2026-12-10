#!/usr/bin/env python3
"""The run's receipts: what this ticket lets it touch, what it owes, what it wrote.

Three checks read them. Each is a refusal in a tool, not a sentence in a skill,
because the sentence was tested and did not hold (docs/CHECKS.md):

    may-write METHOD PATH        platform-api, before a write      "ask first"
    may-say   KEY  <body         tracker, before a public comment  "say it plainly"
    may-close KEY                tracker, before a closing status  "finish first"
    may-park  KEY                tracker, before a waiting status  "tell them first"

Three verbs are for a CLIENT'S OWN LOOKUPS, never for the agent (they are not
in bin/, so they are not on its allow list). The first lookup is the scope
hook, ops/queue/scope KEY: if a fork has written one, it runs once per ticket,
before the first check, whether or not the agent remembered to look anything
up. It works out what the client's rules say this ticket covers and says so:

    grant ID WHY                 this record goes with the ticket too
    owe   ID FIELD VALUE WHY     ...and this write must land before it closes
                                 (VALUE "~regex" matches; "*" is any value)
    hold  WHY                    a person decides this one: no write, no close

And platform-api reports every reply:  saw METHOD PATH BODY  <reply

Off unless the runner exports AGENT_RECEIPTS_FILE and TICKET: a person at a
terminal is not gated. Exit 0 allowed, 3 refused (the reason on stderr, with
what to do instead), 2 usage.

    ops/agent/receipts.py --selftest
"""
import json, os, re, subprocess, sys, tempfile

FILE = os.environ.get("AGENT_RECEIPTS_FILE", "")
TICKET = os.environ.get("TICKET", "")
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))


def env(name, default=""):
    # make 3.81 (macOS) exports an unset config.sh value as two literal quote marks
    return os.environ.get(name, "").strip('"') or default


HOLD = env("HOLDING_STATUS", "Pending")
MAX_WORDS = int(env("REPLY_MAX_WORDS", "150"))
# What a client never needs to hear about. A fork adds its platform's own words.
TOOLING = (r"\bcach(?:e|es|ed|ing)\b|\bCDN\b|\bslug\b|\bREST\b|\bAPI\b|\bTTL\b|\bJSON\b|\bscripts?\b"
           r"|\bmetadata\b|\bpreflight\b|\bpurg(?:e|ed|ing)\b|\bpost ID\b|\bautomat\w+|\bbot\b|\bAI\b")
EXTRA = env("REPLY_TOOLING_WORDS")
HINT = env("ASK_FIRST_HINT")    # one line: the lookup a fork wants tried before the agent asks
DRAFT = env("DRAFT_MARK", "status=draft").split("=", 1)
URL = re.compile(r"https?://[^\s\"'<>\\)\]]+")


def refuse(msg):
    print(f"REFUSED: {msg}", file=sys.stderr)
    sys.exit(3)


def rows():
    try:
        with open(FILE) as f:
            return [json.loads(x) for x in f if x.strip()]
    except FileNotFoundError:
        return []


def add(**row):
    with open(FILE, "a") as f:
        f.write(json.dumps(row) + "\n")


def tracker(*a):
    r = subprocess.run([f"{ROOT}/ops/tracker/tracker", *a], capture_output=True, text=True)
    if r.returncode:
        # Fail closed: a check that cannot read the ticket has checked nothing.
        refuse(f"could not read {a[-1]} to check this ({r.stderr.strip()[:200]}). Try again; if it persists, hand the ticket back.")
    return r.stdout


def ticket(key):
    """(text the requester wrote, comments, the bot's id)."""
    t = json.loads(tracker("get", key))
    cs = json.loads(tracker("comments", key))
    bot = tracker("whoami").strip()
    said = [t.get("summary") or "", t.get("description") or ""] + [c["body"] for c in cs if c["author"] != bot]
    return "\n".join(said), cs, bot


def rid(path):
    """The record a path writes to, or None for a collection (a create).
    ponytail: "last segment with a digit in it". A platform whose collections
    have digits in their names needs its own rule here."""
    last = path.split("?")[0].rstrip("/").split("/")[-1]
    return last if re.search(r"\d", last) else None


def named(i, text):
    # ponytail: a short numeric id can collide with a number in the prose
    # ("doors at 600"). Ids of four characters or more, in practice, do not.
    return bool(re.search(rf"(?<![A-Za-z0-9]){re.escape(i)}(?![A-Za-z0-9])", text))


def answered(cs, bot):
    """Has a person spoken since our last public comment? Then they have
    answered what we asked, and what they agreed to is theirs to authorise."""
    ours = [n for n, c in enumerate(cs) if c["author"] == bot and c["public"]]
    return bool(ours) and any(c["author"] != bot for c in cs[ours[-1] + 1:])


def scope():
    """Run the client's scope hook, once. A rule that depends on the agent
    running the right lookup first holds only as often as the agent does."""
    hook = env("SCOPE_HOOK", f"{ROOT}/ops/queue/scope")
    if os.access(hook, os.X_OK) and not any(r.get("did") == "scoped" for r in rows()):
        add(did="scoped")
        subprocess.run([hook, TICKET], stdout=subprocess.DEVNULL)


def held(rs, what):
    why = [r["why"] for r in rs if r.get("did") == "hold"]
    if why:
        refuse(f"""a person decides this one ({why[0]}). You may not {what}.
  Say in an internal comment exactly what is asked and what you found, assign it to a human, then:
    tracker transition {TICKET} "{HOLD}" """)


def may_write(method, path):
    i = rid(path)
    if i is None:
        return
    scope()
    rs = rows()
    held(rs, "write to the platform")
    made = {r["id"] for r in rs if r.get("did") == "made"}
    lent = {r["id"]: r["why"] for r in rs if r.get("did") == "grant"}
    if i in made or i in lent:
        return
    text, cs, bot = ticket(TICKET)
    if named(i, text) or answered(cs, bot):
        return
    refuse(f"""ask first. Record {i} is not one {TICKET} covers.
  A ticket covers the records it names, the ones a lookup tool says go with them{' (so far: ' + ', '.join(sorted(lent)) + ')' if lent else ''}, and anything you create for it.
  Do not look for another way to write this.{HINT and chr(10) + "  " + HINT} If the request needs it:
    1. finish the records the ticket does cover;
    2. ask the client in ONE public comment: what you did, then the question, naming this page in their words;
    3. tracker transition {TICKET} "{HOLD}"   (a ticket with an open question waits; it is not done)
  and stop. When they answer, the next run may write it.""")


def drafts(rs):
    """Records this run created that nobody but the crew can see yet."""
    out = set()
    for m in (r for r in rs if r.get("did") == "made"):
        last = [w["body"][DRAFT[0]] for w in rs if w.get("did") in ("wrote", "made") and w["id"] == m["id"] and DRAFT[0] in w["body"]]
        if last and str(last[-1]) == DRAFT[1]:
            out.add(m["id"])
    return out


def may_say(key):
    body = sys.stdin.read()
    words = len(URL.sub("", body).split())
    if words > MAX_WORDS:
        refuse(f"""say it plainly. This reply is {words} words; the limit is {MAX_WORDS}.
  Keep: what changed, in the client's words; the link; the one thing they must decide, if any.
  Cut: what you left alone, how you did it, and anything they did not ask and need not act on.""")
    m = re.search(TOOLING + ("|" + EXTRA if EXTRA else ""), body, re.I)
    if m:
        refuse(f"""say it plainly. "{m[0]}" is how the work was done, not what the client asked for.
  Say what they will see ("it's live now", "the new flyer is on the page"), never the mechanism.""")
    if not (FILE and TICKET):
        return
    rs = rows()
    text, _, _ = ticket(key)
    seen = {u.rstrip("/.,") for r in rs for u in r.get("urls", [])} | {u.rstrip("/.,") for u in URL.findall(text)}
    links = [u.rstrip("/.,*_") for u in URL.findall(body)]
    odd = [u for u in links if u not in seen]
    if odd:
        refuse(f"""a link is copied, never composed. Neither the platform nor the ticket gave you: {' '.join(odd)}
  Read the record (platform-api GET, with its link field) and paste the link it returns.
  A draft has no link a client can open: describe it, and ask for their yes.""")
    live = {r["id"] for r in rs if r.get("did") in ("wrote", "made")} - drafts(rs)
    if live and not links and "?" not in body:
        refuse("""say where. You changed a record and the reply has no link to it, so the client has to go looking.
  Read the record (platform-api GET, with its link field) and include the link it returns.""")


def may_close(key):
    scope()
    rs = rows()
    held(rs, "close it")
    wrote = [r for r in rs if r.get("did") in ("wrote", "made")]

    def paid(o):
        for w in wrote:
            if w["id"] == o["id"] and o["field"] in w["body"]:
                got, want = str(w["body"][o["field"]]), o["value"]
                if want == "*" or got == want or want.startswith("~") and re.search(want[1:], got, re.I):
                    return True
        return False
    owed = [o for o in rs if o.get("did") == "owe" and not paid(o)]
    if owed:
        refuse("finish first. Still to do before this ticket can close:\n" + "\n".join(
            f"  - record {o['id']}: {o['field']} = {o['value'].lstrip('~')}   ({o['why']})" for o in owed)
            + f"\n  Do them, or if one should not be done, say why in an internal comment and hand the ticket back: tracker transition {key} \"{HOLD}\"")
    for i in sorted(drafts(rs)):
        refuse(f"""finish first. Record {i}, which you created, is still a {DRAFT[1]}: nobody can see it.
  Work that is waiting for someone's yes is not done. Say what you need in a public comment (a question), then:
    tracker transition {key} "{HOLD}" """)
    _, cs, bot = ticket(key)
    pub = [c for c in cs if c["public"]]
    if not pub or pub[-1]["author"] != bot:
        refuse(f"""finish first. The client has not been told: the last public word on {key} is {'theirs' if pub else 'the ticket itself'}.
  Post one public comment (what changed, with its link), then close.""")


def may_park(key):
    rs = rows()
    if any(r.get("did") == "hold" for r in rs) or not any(r.get("did") in ("wrote", "made") for r in rs):
        return      # a person decides it, or nothing changed: an internal note is the right word
    _, cs, bot = ticket(key)
    pub = [c for c in cs if c["public"]]
    if not pub or pub[-1]["author"] != bot:
        refuse(f"""tell them first. You changed the platform for {key} and are about to leave it waiting, and the client has heard nothing.
  Post ONE public comment: what you set up, in their words, and the one thing you need from them (a question).
  Then run this transition again.""")
    if drafts(rs) and "?" not in pub[-1]["body"]:
        refuse(f"""tell them first. You created a {DRAFT[1]} for {key} that waits on the client's yes, and your reply does not ask for it.
  Post ONE public comment that describes what you set up and ends with the question. Then run this transition again.""")


def saw(method, path, body):
    reply = sys.stdin.read()
    urls = sorted({u.replace("\\/", "/") for u in URL.findall(reply.replace("\\/", "/"))})
    row, i = {"did": "read", "urls": urls}, rid(path)
    if method.upper() not in ("GET", "HEAD", "OPTIONS"):
        try:
            sent = json.loads(body or "{}")
        except ValueError:
            sent = {}
        if i is None:       # a create: the reply names the new record
            try:
                i = str(json.JSONDecoder().raw_decode(reply.lstrip())[0]["id"])
            except (ValueError, KeyError, TypeError):
                i = "?"
            row.update(did="made", id=i, body=sent)
        else:
            row.update(did="wrote", id=i, body=sent)
    if i in drafts(rows() + [row]):
        row["urls"] = []    # a draft's own link is not one a client can open
    if row["urls"] or row["did"] != "read":
        add(**row)


def selftest():
    global FILE, TICKET
    d = tempfile.mkdtemp()
    FILE, TICKET = f"{d}/r.jsonl", "DESK-1"
    os.environ["SCOPE_HOOK"] = os.devnull      # a fork's real hook stays out of the selftest
    state = {"cs": []}
    globals()["ticket"] = lambda key: ("swap the banner on record 1234, see https://x.test/a/", state["cs"], "bot")

    def refused(fn, *a, stdin=None):
        if stdin is not None:
            sys.stdin = __import__("io").StringIO(stdin)
        err, sys.stderr = sys.stderr, open(os.devnull, "w")
        try:
            fn(*a)
            return False
        except SystemExit as e:
            return e.code == 3
        finally:
            sys.stderr = err
    sign = "\n— The crew"
    n = 0
    for want, fn, a, stdin in [
        (False, may_write, ("POST", "/v1/records/1234"), None),        # the ticket names it
        (True,  may_write, ("POST", "/v1/records/5678"), None),        # it does not
        (True,  may_write, ("DELETE", "/v1/records/5678?force=1"), None),
        (False, may_write, ("POST", "/v1/records"), None),             # a create
        (True,  may_write, ("POST", "/v1/records/123"), None),         # 123 is not 1234
        (True,  may_say, ("DESK-1",), "We flushed the cache." + sign),
        (True,  may_say, ("DESK-1",), "word " * 151 + sign),
        (True,  may_say, ("DESK-1",), "It is live: https://x.test/made-up/" + sign),
        (False, may_say, ("DESK-1",), "It is live: https://x.test/a/." + sign),
        (False, may_say, ("DESK-1",), "Which date is this for?" + sign),
        (True,  may_close, ("DESK-1",), None),                         # nobody was told
    ]:
        assert refused(fn, *a, stdin=stdin) == want, (fn.__name__, a, stdin)
        n += 1
    add(did="grant", id="5678", why="the series page follows the next date")
    add(did="owe", id="5678", field="image", value="77", why="the series page follows the next date")
    add(did="owe", id="1234", field="title", value="~gala", why="the flyer's name")
    assert not refused(may_write, "POST", "/v1/records/5678"); n += 1
    sys.stdin = __import__("io").StringIO('{"id": 9001, "link": "https:\\/\\/x.test\\/new\\/"}\nHTTP 201')
    saw("POST", "/v1/records", '{"status": "draft"}')
    assert not refused(may_write, "POST", "/v1/records/9001"); n += 1   # it made that one
    assert refused(may_park, "DESK-1"); n += 1                           # made a record, told nobody
    state["cs"] = [{"author": "bot", "public": True, "body": "Done: https://x.test/a/" + sign}]
    assert refused(may_park, "DESK-1"); n += 1                           # told, but the draft's yes was never asked for
    state["cs"] = [{"author": "bot", "public": True, "body": "We set up the page. OK to publish it?" + sign}]
    assert not refused(may_park, "DESK-1"); n += 1                       # asked
    state["cs"] = [{"author": "bot", "public": True, "body": "Done: https://x.test/a/" + sign}]
    assert refused(may_close, "DESK-1"); n += 1                          # two writes still owed
    for path, body in (("/v1/records/5678", '{"image": 77}'), ("/v1/records/1234", '{"title": "The Gala"}')):
        sys.stdin = __import__("io").StringIO("{}\nHTTP 200")
        saw("POST", path, body)
    assert refused(may_close, "DESK-1"); n += 1                          # ...and its new record is a draft
    assert refused(may_say, "DESK-1", stdin="Here it is: https://x.test/new/" + sign); n += 1   # a draft's link
    sys.stdin = __import__("io").StringIO('{"link": "https://x.test/new/"}\nHTTP 200')
    saw("POST", "/v1/records/9001", '{"status": "live"}')
    assert not refused(may_say, "DESK-1", stdin="Here it is: https://x.test/new/" + sign); n += 1
    assert not refused(may_close, "DESK-1"); n += 1
    assert refused(may_say, "DESK-1", stdin="All done, enjoy." + sign); n += 1   # wrote, no link
    state["cs"] = [{"author": "bot", "public": True, "body": "Done. Want a different title?" + sign}]
    assert not refused(may_close, "DESK-1"); n += 1                      # an offer is not an open ticket
    assert refused(may_write, "POST", "/v1/records/4444"); n += 1
    state["cs"].append({"author": "client", "public": True, "body": "Yes, every week."})
    assert not refused(may_write, "POST", "/v1/records/4444"); n += 1   # they answered
    assert refused(may_close, "DESK-1"); n += 1                          # ...and are owed a reply
    hook, FILE = f"{d}/scope", f"{d}/r2.jsonl"
    with open(hook, "w") as f:
        f.write(f"#!/bin/sh\nAGENT_RECEIPTS_FILE={FILE} TICKET=$1 python3 {os.path.realpath(__file__)} grant 7777 'the hook said so'\n")
    os.chmod(hook, 0o755)
    os.environ["SCOPE_HOOK"] = hook
    state["cs"] = []
    assert not refused(may_write, "POST", "/v1/records/7777") and refused(may_write, "POST", "/v1/records/8888"); n += 1
    assert sum(r.get("did") == "scoped" for r in rows()) == 1; n += 1    # once, not per check
    add(did="hold", why="money")
    assert refused(may_write, "POST", "/v1/records/1234") and refused(may_close, "DESK-1"); n += 1
    print(f"receipts selftest: {n} passed")


def main(a):
    if a == ["--selftest"]:
        return selftest()
    verbs = {"may-write": (may_write, 2), "may-say": (may_say, 1), "may-close": (may_close, 1), "may-park": (may_park, 1),
             "saw": (saw, 3), "grant": (None, 2), "owe": (None, 4), "hold": (None, 1)}
    if not a or a[0] not in verbs or len(a) - 1 != verbs[a[0]][1]:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    if a[0] == "may-say" and not (FILE and TICKET):
        return may_say(a[1])        # the voice half holds for everyone; the link half needs receipts
    if not (FILE and TICKET):
        return
    if a[0] == "grant":
        add(did="grant", id=a[1], why=a[2])
    elif a[0] == "hold":
        add(did="hold", why=a[1])
    elif a[0] == "owe":
        add(did="owe", id=a[1], field=a[2], value=a[3], why=a[4])
    else:
        verbs[a[0]][0](*a[1:])


if __name__ == "__main__":
    main(sys.argv[1:])
