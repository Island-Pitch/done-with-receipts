#!/usr/bin/env python3
"""Route a ticket. The skill's triage section as a tool, not as prose.

    ops/queue/triage.py DESK-123          # fetches summary AND description
    ops/queue/triage.py --summary "[Some Prefix] a title" [--body TEXT]
    ops/queue/triage.py --selftest

WHY A TOOL. The routing table existed twice — as prose in the skill and as
machine-readable `route:` values in scenarios.yaml. Only one of those has to be
in the model's context, and it is not the prose: it cost ~4,200 tokens on every
run, could not be tested, and drifted from reality for ~18 months (one label
arrived 23 times while appearing in no skill and no filer; every one of those
tickets escalated).

The YAML stays the source of truth; this reads it. Keep CI asserting that every
family occurring in the live corpus is still covered.

PRECEDENCE is the part prose got wrong twice, so it is explicit and tested:
money and outages win over ANY prefix, because those are the two families where
acting wrongly costs real money or uptime. Hands-off (code-shaped) concepts come
next, also before prefixes: whoever files a ticket chooses its prefix, so a prefix
must never be able to launder code work into an autonomous route. Substring beats
literal because upstream relabels without warning.

The runner, not the agent, acts on never_autonomous: ops/agent/lambda-run.sh
routes every ticket here first and never launches the agent on one.

route values:
  pipeline   run the work pipeline autonomously
  triage     read it, decide, act on what maps to a known flow; escalate the rest
  escalate   internal comment + assign the human + holding status
  hands-off  code-shaped and gated — leave it claimable, name it in the summary
"""
import json
import os
import re
import subprocess
import sys
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCENARIOS = os.environ.get(
    "SCENARIOS_FILE", os.path.join(ROOT, "ops", "queue", "scenarios.yaml"))

# ── Highest precedence first ──────────────────────────────────────────────────
# \b on short tokens — substring-matching them hits unrelated words and silently
# escalates half the queue.
# Over-matching is the safe direction: a false hit costs a person a minute, a
# miss can cost real money. Zero-price wording counts: "make it free" is a price
# change. Text is NFKC-normalised first, so a full-width ＄ is a $.
MONEY = re.compile(
    r"\$\s*\d|\d\s*\$|[€£]\s*\d|\b\d+(\.\d+)?\s*(usd|eur|gbp|dollars?)\b"
    r"|\b(pricing|price|prices|priced|repric\w*|refunds?|invoices?|discounts?)\b"
    r"|\b(comp|comps|comped)\b|\bticket types?\b"
    r"|\b(fees?|charges?|charged|costs?|admission|payments?|coupons?|promo codes?)\b"
    r"|\bwaiv\w*|\bno charge\b|\bfor free\b"
    r"|\bfree (of charge|entry|admission|tickets?|rsvp)\b", re.I)
# A form the filer stamps on every ticket carries a money LABEL whether or not
# anyone mentioned money, and one blank "Entry fee:" line once sent nearly a whole
# queue to a person. So an UNSTATED amount is dropped from the body before the
# checks run. Only these two shapes, and nothing that gives or asks for a value:
#   1. a blank field ("- Entry fee:") whose next line is a sibling field. Not one
#      followed by its own list, and not one followed by a number.
#   2. "entry fee not listed" / "price is not shown on the flyer": the filer
#      describing an attachment. "The price is not listed on the page" is a
#      person reporting a problem, and still counts.
UNSTATED = re.compile(
    r"^(?P<b>[ \t]*[-*•]?[ \t]*)[A-Za-z][\w /&-]{0,30}:[ \t]*"
    r"(?=\n\s*\Z|\Z|\n(?:[ \t]*\n)*(?P=b)[A-Za-z][\w /&-]{0,30}:(?![ \t]*[(~]?\d))"
    r"|\b(?:charges?|fees?|costs?|prices?|pricing|admission)"
    r"(?:\s*(?:/|and|or)\s*\w+){0,2}(?:"
    r"\s*:?\s*not (?:listed|shown|specified|stated)\b(?!\s+(?:on|in|at|anywhere)\b)"
    r"|\s*:?\s*(?:(?:is|are)\s+)?(?:not|(?:is|are)n['’]t) (?:listed|shown|specified|stated)"
    r" (?:on|in) the (?:flyer|poster|artwork|graphic|image|attachment)\b)", re.I | re.M)
# An outage must be outage-SHAPED, never the bare word "down". A product or
# campaign name can contain "Down", and a bare \bdown\b once escalated an old,
# ordinary ticket as an urgent outage. Names are the hazard here, not a rarity:
# the body of a real ticket is full of them.
OUTAGE = re.compile(
    r"\boutage\b|\b(is|are|was|went|going)\s+down\b"
    r"|\bdown\s+(for|since)\b|\bsite\s+down\b|\boffline\b"
    r"|\bwhite screen\b|\b(fatal|critical) error\b|\b50[0234]( error)?\b"
    r"|\bbad gateway\b|\bservice unavailable\b|\bsite (is )?(broken|unreachable)\b"
    r"|\bnot loading\b|\bcan'?t (load|reach|access) the site\b", re.I)


def load_scenarios(path=None):
    path = path or SCENARIOS
    try:
        import yaml
    except ImportError:
        sys.exit("ERROR: PyYAML is required (pip install pyyaml, or "
                 "apt-get install python3-yaml)")
    with open(path, encoding="utf-8") as fh:
        return yaml.safe_load(fh) or {}


def route(summary, body="", scen=None):
    scen = scen if scen is not None else load_scenarios()
    body = UNSTATED.sub(" ", unicodedata.normalize("NFKC", body).replace("\r\n", "\n"))
    text = unicodedata.normalize("NFKC", summary) + "\n" + body
    summary = unicodedata.normalize("NFKC", summary)

    # 1. never_autonomous beats everything, prefixed or not.
    if MONEY.search(text):
        return dict(route="escalate", rule="money", family=None,
                    never_autonomous=True,
                    why="touches money (pricing/comps/ticket types/refunds) — "
                        "acting wrongly costs real money. Outranks any prefix.")
    if OUTAGE.search(text):
        return dict(route="escalate", rule="outage", family=None,
                    never_autonomous=True,
                    why="outage-shaped — needs a human NOW. Do not queue it.")

    fams = scen.get("families") or []

    # 1b. Code-shaped concepts outrank any prefix the filer chose.
    for f in fams:
        if f.get("route") != "hands-off":
            continue
        for p in f.get("match") or []:
            if re.search(p, text, re.I):
                return dict(route="hands-off", rule="hands-off", family=f.get("id"),
                            never_autonomous=bool(f.get("never_autonomous")),
                            why=f.get("notes", "").strip() or f"matched /{p}/")

    # 2. Literal prefix match.
    for f in fams:
        pre = f.get("prefix")
        if pre and summary.strip().lower().startswith(pre.lower()):
            return dict(route=f.get("route", "triage"), rule="prefix",
                        family=f.get("id"),
                        never_autonomous=bool(f.get("never_autonomous")),
                        why=f.get("notes", "").strip() or f"matched prefix {pre!r}")

    # 3. Substring/concept match — upstream relabels without warning, so match
    #    the CONCEPT, never only the exact literal.
    for f in fams:
        pats = f.get("match") or []
        for p in pats:
            if re.search(p, text, re.I):
                return dict(route=f.get("route", "triage"), rule="substring",
                            family=f.get("id"),
                            never_autonomous=bool(f.get("never_autonomous")),
                            why=f.get("notes", "").strip() or f"matched /{p}/")

    # 4. No match is NOT out of scope. An unprefixed ticket is a human writing
    #    prose instead of a filer emitting a label — steadily 15-20% of the
    #    corpus, not a legacy pattern. Read the body and escalate what you
    #    cannot place: the cost of over-escalating is a stalled queue, the cost
    #    of over-acting is a wrong write on a live client site.
    return dict(route="triage", rule="no-match", family=None,
                never_autonomous=False,
                why="no family matched. READ THE BODY. Route what maps to a "
                    "known flow; escalate the rest. When two readings conflict, "
                    "escalate.")


def summary_of(key):
    """(summary, description text). The body matters: the money and outage
    checks read it, and a refund asked for under an innocent title is still a
    refund."""
    out = subprocess.run(
        [os.path.join(ROOT, "ops", "tracker", "tracker"), "get", key],
        capture_output=True, text=True, timeout=60)
    if out.returncode != 0:
        sys.exit(f"could not read {key}: {out.stderr.strip()[:300]}")
    try:
        d = json.loads(out.stdout)
        return d.get("summary") or "", d.get("description") or ""
    except ValueError:
        sys.exit("could not parse `tracker get` output")


def selftest():
    scen = load_scenarios()
    fails = []

    def check(name, got, want):
        if got != want:
            fails.append(f"{name}: expected {want}, got {got}")

    check("money beats prefix",
          route("[Routine Update] bump the plan to $25", scen=scen)["route"], "escalate")
    check("money sets never_autonomous",
          route("please refund the March invoice", scen=scen)["never_autonomous"], True)
    check("outage escalates",
          route("the site is down", scen=scen)["route"], "escalate")
    check("a title containing 'down' is NOT an outage",
          route("[Routine Update] Countdown banner swap", scen=scen)["rule"]
          in ("prefix", "substring", "no-match"), True)
    check("money in the BODY escalates under an innocent title",
          route("[Routine Update] small change", "also please refund my last order", scen=scen)["route"], "escalate")
    for t in ("make the starter plan free of charge", "the setup fee is now $0",
              "waive the booking fee", "change the price to 15 USD",
              "full-width ＄25 is still money"):
        check(f"money wording: {t}", route(t, scen=scen)["rule"], "money")
    form = "- Title: Gala\n- Entry fee:{}\n- Dress code: black tie"
    for t in ("", " ", " Not listed", " Not listed on the poster (ask the venue)"):
        check(f"a form's unstated amount is not money: {t!r}",
              route("[Routine Update] x", form.format(t), scen=scen)["rule"], "prefix")
    for t in ("Setup fee:", "(entry fee not listed on the flyer)", "Prices are not shown on the flyer.",
              "Fees and times aren’t listed on the poster."):
        check(f"unstated: {t}", route("[Routine Update] x", t, scen=scen)["rule"], "prefix")
    for t in (form.format(" 15 at the door"), form.format("\n  15 at the door"), form.format(" waived"),
              "New price:\nAdult: 15\nChild: 8", "New price:\n- Adult: 15", "New price:\n\n15",
              "Price:\nplease make it 15", "The price is not listed on the page. Please add it.",
              "Price not shown on the site", "Entry fee not listed on the flyer, the price is 15",
              "- Entry fee:\n- Notes: refund the deposit", "- Entry fee: Not listed, charge 15"):
        check(f"still money: {t!r}", route("[Routine Update] x", t, scen=scen)["rule"], "money")
    check("a title is never stripped", route("[Routine Update] fees:", scen=scen)["rule"], "money")
    check("502 bad gateway is an outage", route("getting a 502 bad gateway", scen=scen)["rule"], "outage")
    check("a filer's prefix cannot launder code work",
          route("[Routine Update] please fix the plugin", scen=scen)["route"], "hands-off")
    check("unmatched routes to triage, not escalate",
          route("hello can you have a look at something", scen=scen)["route"], "triage")
    # Every family in the YAML must be reachable and carry a known route.
    valid = {"pipeline", "triage", "escalate", "hands-off"}
    for f in scen.get("families") or []:
        if f.get("route") not in valid:
            fails.append(f"family {f.get('id')}: bad route {f.get('route')!r}")
        if not f.get("prefix") and not f.get("match"):
            fails.append(f"family {f.get('id')}: unreachable (no prefix, no match)")

    for line in fails:
        print("FAIL " + line)
    print(f"{'FAILED' if fails else 'PASS'}: {len(fails)} problem(s)")
    return 1 if fails else 0


def main():
    args = sys.argv[1:]
    if "--selftest" in args:
        sys.exit(selftest())
    usage = ('usage: triage.py DESK-123 | --summary "<title>" '
             '[--body "<text>"] | --selftest')
    # Refuse, never ignore: an unrecognised flag here once meant every ticket
    # body silently skipped the money and outage checks.
    opts, rest, i = {}, [], 0
    while i < len(args):
        if args[i] in ("--summary", "--body"):
            if i + 1 >= len(args):
                sys.exit(f"{args[i]} needs a value\n{usage}")
            opts[args[i]] = args[i + 1]; i += 2
        elif args[i].startswith("-"):
            sys.exit(f"unknown option {args[i]}\n{usage}")
        else:
            rest.append(args[i]); i += 1
    if "--summary" in opts:
        summary, body = opts["--summary"], opts.get("--body", "")
    elif len(rest) == 1 and re.match(r"^[A-Z]+-[0-9]{1,6}$", rest[0]) and not opts:
        summary, body = summary_of(rest[0])
    else:
        sys.exit(usage)
    out = route(summary, body)
    print(json.dumps(out, indent=2))
    # Binding, not advice: unattended, the write tool and the closing transition
    # now refuse this ticket (ops/agent/receipts.py, docs/CHECKS.md).
    receipts = [sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../agent/receipts.py")]
    if args and os.environ.get("TICKET") == args[0]:
        if out.get("never_autonomous"):
            subprocess.run(receipts + ["hold", str(out.get("why") or out.get("family") or "never autonomous")])
        # ...and what the client's scope hook found, as lines to follow.
        sys.stdout.flush()
        subprocess.run(receipts + ["brief", args[0]])


if __name__ == "__main__":
    main()
