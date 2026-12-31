"""HTTP front door for the ticket agent.

A Jira automation rule ("assignee changed to the bot", or "someone commented")
POSTs here; this validates the shared secret, pulls the issue key out, and kicks
the agent off ASYNCHRONOUSLY before returning 202.

THE ASYNC HOP IS NOT AN OPTIMISATION, IT IS THE WHOLE POINT. The API gateway's
integration timeout is a hard 30 seconds and the agent can run for 900, so a
synchronous wiring cannot work at all — and worse, Jira would time out and
RETRY, producing duplicate runs on the same ticket. Returning 202 immediately is
what makes the webhook safe.

Runtime: a plain managed python runtime (the cloud SDK is built in). Deployed by
ops/agent/deploy-lambda.sh, separately from the agent image.
"""
import hmac
import json
import os
import re

import boto3

AGENT = os.environ.get("AGENT_FUNCTION", "ticket-agent")
SECRET = os.environ.get("TRIGGER_SECRET", "")
DESK = os.environ.get("DESK_PROJECT", "DESK")
KEY_RE = re.compile(rf"^{re.escape(DESK)}-[0-9]{{1,19}}$")

lam = boto3.client("lambda")


def _reply(code, body):
    return {
        "statusCode": code,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(body),
    }


def handler(event, _context):
    # The gateway lower-cases header names; the sender sends whatever was
    # configured.
    headers = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    supplied = headers.get("x-trigger-secret", "")
    # compare_digest, not ==, so a wrong secret cannot be recovered by timing.
    if not SECRET or not hmac.compare_digest(supplied, SECRET):
        print("rejected: bad or missing X-Trigger-Secret")
        return _reply(403, {"error": "forbidden"})

    try:
        payload = json.loads(event.get("body") or "{}")
    except ValueError:
        return _reply(400, {"error": "body is not JSON"})

    # Accept a bare {"ticket": …} as well as the sender's own smart-value
    # shapes, since the rule author may wire either.
    ticket = (
        payload.get("ticket")
        or payload.get("issueKey")
        or payload.get("key")
        or (payload.get("issue") or {}).get("key")
        or ""
    ).strip()

    # Anything that is not a well-formed key is refused HERE rather than being
    # handed to a shell downstream. The agent re-validates too; this is the
    # outer gate.
    if not KEY_RE.match(ticket):
        print(f"rejected: bad ticket key {ticket!r}")
        return _reply(400, {"error": f"expected a {DESK}-### ticket key"})

    # InvocationType='Event' => fire and forget. With the agent pinned to
    # reserved concurrency 1, a second ticket QUEUES rather than running
    # alongside, which is what stops two runs claiming the same work.
    lam.invoke(
        FunctionName=AGENT,
        InvocationType="Event",
        Payload=json.dumps({"ticket": ticket}).encode(),
    )
    print(f"dispatched {ticket}")
    return _reply(202, {"status": "accepted", "ticket": ticket})
