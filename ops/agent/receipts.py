#!/usr/bin/env python3
"""The run's receipts: what this ticket lets it touch, what it owes, what it wrote.

Three checks read them. Each is a refusal in a tool, not a sentence in a skill,
because the sentence was tested and did not hold (docs/CHECKS.md):

    may-write METHOD PATH        platform-api, before a write      "ask first"
    may-say   KEY  <body         tracker, before a public comment  "say it plainly"
    may-close KEY                tracker, before a closing status  "finish first"
    may-park  KEY                tracker, before a waiting status  "tell them first"
    may-escalate KEY             tracker, before an escalation     "ask, don't escalate"

Three verbs are for a CLIENT'S OWN LOOKUPS, never for the agent (they are not
in bin/, so they are not on its allow list). The first lookup is the scope
hook, ops/queue/scope KEY: if a fork has written one, it runs once per ticket,
before the first check, whether or not the agent remembered to look anything
up. It works out what the client's rules say this ticket covers and says so:

    grant ID WHY                 this record goes with the ticket too
    owe   ID FIELD VALUE WHY     ...and this write must land before it closes
                                 (VALUE "~regex" matches; "*" is any value)
    hold  WHY                    a person decides this one: no write, no close
    ask   ID FIELD VALUE QUESTION  the client decides this write: ask, wait, and when
                                 they answer, the write is owed (a "no" drops it)
    reader NAME                  who the public reply is for; it must greet them
    note  TEXT                   one line for the brief: the next command, a thing to flag
    gap   WHAT                   the lookup could not check WHAT (its data was missing or
                                 stale). Not "none found": the ticket cannot close until an
                                 internal comment tells the crew. A scope hook that exits
                                 non-zero records one by itself.

    brief KEY                    prints all of the above for the agent, in plain words.
                                 A triage tool ends with it: a small model follows a
                                 line it was handed far more often than one it must derive.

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
# Durable across runs: receipts are wiped every start; this marker on an internal
# ticket comment is how a gap from an earlier run still blocks close. It is not
# "the crew was told" — that takes a separate internal note from the agent.
GAP_MARK = "receipts-gap:"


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


def remember_gap(what):
    """Record a gap for this run and leave it on the ticket for the next."""
    add(did="gap", what=what)
    body = f"{GAP_MARK} {what}"
    # Soft read: a lookup must still be able to record the in-run receipt if the
    # tracker is briefly down; may_close will refuse until the crew is told.
    r = subprocess.run([f"{ROOT}/ops/tracker/tracker", "comments", TICKET], capture_output=True, text=True)
    if r.returncode == 0:
        try:
            cs = json.loads(r.stdout)
        except ValueError:
            cs = []
        bot = subprocess.run([f"{ROOT}/ops/tracker/tracker", "whoami"], capture_output=True, text=True).stdout.strip()
        if any(c.get("author") == bot and not c.get("public") and (c.get("body") or "").strip() == body for c in cs):
            return
    subprocess.run([f"{ROOT}/ops/tracker/tracker", "comment", TICKET, "internal"],
                   input=body + "\n", capture_output=True, text=True)


def open_gaps(rs, cs, bot):
    """Gaps from this run's receipts and from earlier runs' durable markers."""
    out = []
    for what in [r["what"] for r in rs if r.get("did") == "gap"]:
        if what not in out:
            out.append(what)
    for c in cs:
        if c["author"] == bot and not c["public"]:
            b = c["body"].strip()
            if b.startswith(GAP_MARK):
                what = b[len(GAP_MARK):].strip()
                if what and what not in out:
                    out.append(what)
    return out


def gaps_told(cs, bot):
    """An internal note that is not only a gap marker: the crew has been told."""
    return any(c["author"] == bot and not c["public"] and not c["body"].strip().startswith(GAP_MARK) for c in cs)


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


NO = re.compile(r"^\W*(no\b|nope\b|don'?t\b|do not\b|leave\b|neither\b|skip\b|just (this|the one))", re.I)


def asked(rs, cs, bot):
    """(questions still open, questions the client said yes to, as owed writes).
    ponytail: the newest thing a person said after any public comment of ours
    answers every open question, and anything not starting with a "no" is a yes.
    Two unrelated questions on one ticket need per-question matching."""
    qs = [r for r in rs if r.get("did") == "ask"]
    ours = [n for n, c in enumerate(cs) if c["author"] == bot and c["public"]]
    said = [c["body"] for c in cs[ours[0] + 1:] if c["author"] != bot] if ours else []
    if not qs or not said:
        return qs, []
    if NO.search(said[-1]):
        return [], []
    return [], [dict(q, why=f'the client answered "{" ".join(said[-1].split())[:80]}"') for q in qs]


def scope():
    """Run the client's scope hook, once. A rule that depends on the agent
    running the right lookup first holds only as often as the agent does."""
    hook = env("SCOPE_HOOK", f"{ROOT}/ops/queue/scope")
    if os.access(hook, os.X_OK) and not any(r.get("did") == "scoped" for r in rows()):
        add(did="scoped")
        code = subprocess.run([hook, TICKET], stdout=subprocess.DEVNULL).returncode
        if code:    # a hook that died has scoped nothing; silence would read as "nothing more to do"
            remember_gap(f"what else goes with this ticket (the scope lookup failed, exit {code})")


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
    q = [r["q"] for r in asked(rs, cs, bot)[0] if r["id"] == i]
    if q:
        refuse(f"""ask first. Record {i} is the client's call, and they have not been asked:
    {q[0]}
  Finish the records the ticket does cover, put that question in your ONE public comment, then:
    tracker transition {TICKET} "{HOLD}"
  and stop. When they answer, the next run writes it.""")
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
    # A question to the client is the part of a reply they most need; it is not counted.
    words = len(URL.sub("", "\n\n".join(p for p in re.split(r"\n\s*\n", body) if "?" not in p)).split())
    if words > MAX_WORDS:
        refuse(f"""say it plainly. This reply is {words} words, not counting a paragraph that asks a question; the limit is {MAX_WORDS}.
  Keep: what changed, in the client's words; the links; anything they should check or decide, as a question in its own paragraph.
  Cut: how you did it, and what you left alone.""")
    m = re.search(TOOLING + ("|" + EXTRA if EXTRA else ""), body, re.I)
    if m:
        refuse(f"""say it plainly. "{m[0]}" is how the work was done, not what the client asked for.
  Say what they will see ("it's live now", "the new flyer is on the page"), never the mechanism.""")
    if not (FILE and TICKET):
        return
    rs = rows()
    who = [r["name"] for r in rs if r.get("did") == "reader"]
    if who and who[-1].lower() not in body.lower():
        refuse(f"""say who. This reply goes to {who[-1]}, and it does not use their name.
  Open with it ("Thanks {who[-1]} — ...").""")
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
    # Two or three pages changed: each gets its link. More than that, one link and a count will do.
    page = {}
    for r in rs:
        if r.get("did") in ("wrote", "made") and r["id"] in live and r.get("urls"):
            page.setdefault(r["id"], set()).update(u.rstrip("/.,") for u in r["urls"])
    lost = [sorted(us)[0] for i, us in sorted(page.items()) if not us & set(links)]
    if links and lost and len(page) <= 3:
        refuse("say where. You changed more than one page; the reply links some and not others. Add:\n  " + "\n  ".join(lost))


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
    _, cs, bot = ticket(key)
    waiting, agreed = asked(rs, cs, bot)
    if waiting:
        refuse("finish first. The client has a question to answer before this ticket can close:\n" + "\n".join(f"  - {q['q']}" for q in waiting)
               + f"\n  Do the rest, put the question in your ONE public comment (what you did, then the question), then:\n    tracker transition {key} \"{HOLD}\"")
    owed = [o for o in [r for r in rs if r.get("did") == "owe"] + agreed if not paid(o)]
    if owed:
        refuse("finish first. Still to do before this ticket can close:\n" + "\n".join(
            f"  - record {o['id']}: {o['field']} = {o['value'].lstrip('~')}   ({o['why']})" for o in owed)
            + f"\n  Do them, or if one should not be done, say why in an internal comment and hand the ticket back: tracker transition {key} \"{HOLD}\"")
    gaps = open_gaps(rs, cs, bot)
    # ponytail: any internal comment of ours (other than a gap marker) counts as
    # the crew being told, this run or an earlier one. Match its text against the
    # gap if agents learn to post an empty one.
    if gaps and not gaps_told(cs, bot):
        refuse("finish first. A lookup could not check:\n" + "\n".join(f"  - {g}" for g in gaps)
               + f"\n  That is not the same as nothing being there. Do not ask the client about it."
                 f"\n  Say in an internal comment what was not checked, so a person can look, then close {key}.")
    for i in sorted(drafts(rs)):
        refuse(f"""finish first. Record {i}, which you created, is still a {DRAFT[1]}: nobody can see it.
  Work that is waiting for someone's yes is not done. Say what you need in a public comment (a question), then:
    tracker transition {key} "{HOLD}" """)
    pub = [c for c in cs if c["public"]]
    if not pub or pub[-1]["author"] != bot:
        refuse(f"""finish first. The client has not been told: the last public word on {key} is {'theirs' if pub else 'the ticket itself'}.
  Post one public comment (what changed, with its link), then close.""")


def may_park(key):
    scope()
    rs = rows()
    if any(r.get("did") == "hold" for r in rs):
        return      # a person decides it: an internal note is the right word
    _, cs, bot = ticket(key)
    pub = [c for c in cs if c["public"]]
    waiting = asked(rs, cs, bot)[0]
    if waiting and (not pub or pub[-1]["author"] != bot or "?" not in pub[-1]["body"]):
        refuse(f"""tell them first. {key} waits on the client, and they have not been asked:
    {waiting[0]['q']}
  Post ONE public comment: what you did (if anything), then that question. Then run this transition again.""")
    if not any(r.get("did") in ("wrote", "made") for r in rs):
        return      # nothing changed
    if not pub or pub[-1]["author"] != bot:
        refuse(f"""tell them first. You changed the platform for {key} and are about to leave it waiting, and the client has heard nothing.
  Post ONE public comment: what you set up, in their words, and the one thing you need from them (a question).
  Then run this transition again.""")
    if drafts(rs) and "?" not in pub[-1]["body"]:
        refuse(f"""tell them first. You created a {DRAFT[1]} for {key} that waits on the client's yes, and your reply does not ask for it.
  Post ONE public comment that describes what you set up and ends with the question. Then run this transition again.""")


def may_escalate(key):
    scope()
    if any(r.get("did") == "hold" for r in rows()):
        return
    refuse(f"""ask, don't escalate. Nothing says a person on the crew must decide {key}.
  If you need the client's answer: say what you did and ask in ONE public comment, then
    tracker transition {key} "{HOLD}"
  If you are blocked: say exactly what is blocked in an internal comment, assign a human, and use the same status.""")


def brief(key):
    """What the lookups found, as lines the agent can follow."""
    scope()
    rs = rows()
    out = [f"A PERSON DECIDES THIS TICKET ({r['why']}). Do not write to the platform or close it." for r in rs if r.get("did") == "hold"][:1]
    out += [f"Reply to: {r['name']}. Open the public comment with their name." for r in rs if r.get("did") == "reader"][-1:]
    waiting, agreed = asked(rs, *ticket(key)[1:]) if any(r.get("did") == "ask" for r in rs) else ([], [])
    for o in [r for r in rs if r.get("did") == "owe"] + agreed:
        what = f"update {o['field']}" if o["value"] == "*" else f"{o['field']} = {o['value'].lstrip('~')}"
        out.append(f"Must be done before this closes: record {o['id']}: {what}   ({o['why']})")
    due = {r["id"] for r in rs if r.get("did") in ("owe", "ask")}
    for i, why in sorted({r["id"]: r["why"] for r in rs if r.get("did") == "grant" and r["id"] not in due}.items()):
        out.append(f"May also be changed: record {i}   ({why})")
    for q in waiting:
        out.append(f"Do NOT change record {q['id']} yet. Ask the client, in your public comment: {q['q']}\n"
                   f"  Then the ticket waits: tracker transition {key} \"{HOLD}\"  (not a closing status)")
    # Soft-read: a prior run's gap lives on the ticket; do not fail the brief for it.
    cs, bot = [], ""
    prior = subprocess.run([f"{ROOT}/ops/tracker/tracker", "comments", key], capture_output=True, text=True)
    who = subprocess.run([f"{ROOT}/ops/tracker/tracker", "whoami"], capture_output=True, text=True)
    if prior.returncode == 0 and who.returncode == 0:
        try:
            cs, bot = json.loads(prior.stdout), who.stdout.strip()
        except ValueError:
            pass
    out += [f"NOT CHECKED, a lookup could not answer: {g}. Do not guess and do not ask the client about it. "
            "Do this ticket's own records, and say in an internal comment what was not checked."
            for g in open_gaps(rs, cs, bot)]
    out += [r["text"] for r in rs if r.get("did") == "note"]
    if out:
        # "covers" read as the whole job: a small model did only these lines and closed
        print("\nCHECKS ON THIS TICKET (the write tool and the closing step enforce these)\n- " + "\n- ".join(out)
              + ("" if out[0].startswith("A PERSON") else
                 "\nThese are the minimum, not the whole job: still do everything the ticket's procedure asks for."))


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
    # a question the client must answer: ask, wait, and their yes becomes an owed write
    FILE = f"{d}/r3.jsonl"
    add(did="scoped"); add(did="ask", id="6000", field="image", value="77", q="The same flyer on the other night too?")
    add(did="reader", name="Robin")
    assert refused(may_escalate, "DESK-1"); n += 1                        # nothing says a person decides
    assert refused(may_write, "POST", "/v1/records/6000"); n += 1
    assert refused(may_say, "DESK-1", stdin="Thanks! Which night?" + sign); n += 1           # no name
    assert not refused(may_say, "DESK-1", stdin="Thanks Robin — one thing.\n\n" + "word " * 200 + "?" + sign); n += 1   # a question is not counted
    state["cs"] = [{"author": "bot", "public": True, "body": "Thanks Robin, it is up: https://x.test/a/" + sign}]
    assert refused(may_close, "DESK-1") and refused(may_park, "DESK-1"); n += 1   # told, never asked
    state["cs"] = [{"author": "bot", "public": True, "body": "Up. The other night too?" + sign}]
    assert refused(may_close, "DESK-1") and not refused(may_park, "DESK-1"); n += 1   # asked: it waits
    state["cs"].append({"author": "client", "public": True, "body": "Yes"})
    assert not refused(may_write, "POST", "/v1/records/6000"); n += 1
    state["cs"].append({"author": "bot", "public": True, "body": "Thanks Robin, done." + sign})
    assert refused(may_close, "DESK-1"); n += 1                           # their yes is now owed
    sys.stdin = __import__("io").StringIO('{"link": "https://x.test/b/"}\nHTTP 200')
    saw("POST", "/v1/records/6000", '{"image": 77}')
    assert not refused(may_close, "DESK-1"); n += 1
    sys.stdin = __import__("io").StringIO('{"link": "https://x.test/a/"}\nHTTP 200')
    saw("POST", "/v1/records/1234", '{"image": 77}')
    assert refused(may_say, "DESK-1", stdin="Thanks Robin, both are up: https://x.test/a/" + sign); n += 1   # two pages, one link
    assert not refused(may_say, "DESK-1", stdin="Thanks Robin: https://x.test/a/ and https://x.test/b/" + sign); n += 1
    FILE = f"{d}/r4.jsonl"
    add(did="scoped"); add(did="ask", id="6000", field="image", value="77", q="The other night too?")
    state["cs"] = [{"author": "bot", "public": True, "body": "Up. The other night too?" + sign},
                   {"author": "client", "public": True, "body": "No, leave that one."},
                   {"author": "bot", "public": True, "body": "Left as is." + sign}]
    assert not refused(may_close, "DESK-1"); n += 1                       # a no drops it
    # a lookup that could not look: the crew is told before the ticket closes
    FILE = f"{d}/r5.jsonl"
    add(did="scoped"); add(did="gap", what="whether this record has a parent page (the list was empty)")
    state["cs"] = [{"author": "bot", "public": True, "body": "Done: https://x.test/a/" + sign}]
    assert refused(may_close, "DESK-1"); n += 1                           # client told, crew not
    state["cs"].insert(0, {"author": "bot", "public": False, "body": "The parent page was not checked: the list was empty."})
    assert not refused(may_close, "DESK-1"); n += 1
    # a gap from an earlier run: receipts were wiped; the durable marker remains
    FILE = f"{d}/r5b.jsonl"
    add(did="scoped")
    state["cs"] = [{"author": "bot", "public": False, "body": f"{GAP_MARK} whether this record has a parent page (the list was empty)"},
                   {"author": "bot", "public": True, "body": "Done: https://x.test/a/" + sign}]
    assert refused(may_close, "DESK-1"); n += 1                           # marker alone is not "crew told"
    state["cs"].insert(0, {"author": "bot", "public": False, "body": "The parent page was not checked: the list was empty."})
    assert not refused(may_close, "DESK-1"); n += 1
    FILE = f"{d}/r6.jsonl"
    with open(hook, "w") as f:
        f.write("#!/bin/sh\nexit 7\n")
    scope()
    assert [r["what"] for r in rows() if r.get("did") == "gap"] == ["what else goes with this ticket (the scope lookup failed, exit 7)"]; n += 1
    os.environ["SCOPE_HOOK"] = os.devnull
    FILE = f"{d}/r2.jsonl"
    state["cs"] = []
    add(did="hold", why="money")
    assert not refused(may_escalate, "DESK-1"); n += 1
    assert refused(may_write, "POST", "/v1/records/1234") and refused(may_close, "DESK-1"); n += 1
    print(f"receipts selftest: {n} passed")


def main(a):
    if a == ["--selftest"]:
        return selftest()
    verbs = {"may-write": (may_write, 2), "may-say": (may_say, 1), "may-close": (may_close, 1), "may-park": (may_park, 1),
             "saw": (saw, 3), "grant": (None, 2), "owe": (None, 4), "hold": (None, 1),
             "may-escalate": (may_escalate, 1), "brief": (brief, 1), "ask": (None, 4), "reader": (None, 1), "note": (None, 1), "gap": (None, 1)}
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
    elif a[0] == "ask":
        add(did="ask", id=a[1], field=a[2], value=a[3], q=a[4])
    elif a[0] == "reader":
        add(did="reader", name=a[1])
    elif a[0] == "note":
        add(did="note", text=a[1])
    elif a[0] == "gap":
        remember_gap(a[1])
    elif a[0] == "owe":
        add(did="owe", id=a[1], field=a[2], value=a[3], why=a[4])
    else:
        verbs[a[0]][0](*a[1:])


if __name__ == "__main__":
    main(sys.argv[1:])
