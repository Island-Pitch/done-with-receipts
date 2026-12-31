# HubSpot — the HubSpot adapter's field notes

`ops/tracker/hubspot/adapter` is the transport behind `tracker` for HubSpot
Service, for a desk that lives in HubSpot tickets instead of Jira. The **ticket**
is the issue. The **inbox conversation** attached to it is where the customer
is. The contract is [ops/tracker/CONTRACT.md](../ops/tracker/CONTRACT.md).

> **Status: proven against a fake, not a live account.** `make tracker-test`
> runs the whole contract against `scripts/demo/mock-hubspot.py`, which was
> written from HubSpot's 2026-09 API docs. Before real use, run the conformance
> test on a sandbox ticket (below), and read
> [What is not proven yet](#what-is-not-proven-yet).

## Setup

1. **Two ticket pipelines.** One for the desk, one for escalated work. Give each
   its own; the adapter refuses if they are the same.
2. **A HubSpot user for the bot.** Replies are sent as this user and tickets are
   assigned to it. Use its *user* id, not its *owner* id: they are different
   numbers, and `GET /crm/owners/2026-09` shows both.
3. **A token** with these scopes: read and write on tickets, notes and
   conversations (`conversations.read`, `conversations.write`), and read on
   contacts, calls, owners and pipelines. A 403 names the scope that is missing.
4. **Settings:**

   ```bash
   TRACKER=hubspot
   HUBSPOT_TOKEN=
   HUBSPOT_USER_ID=<bot user id>
   HUBSPOT_PIPELINE=<desk pipeline id>
   HUBSPOT_ESCALATION_PIPELINE=<escalation pipeline id>
   CLAIMABLE_STATUSES="New,Waiting on us"
   ```

   `DESK_PROJECT` and `ESCALATION_PROJECT` set the two key prefixes; they default
   to `DESK` and `DELIV`.

   On the unattended Lambda runner the token comes from
   `$SECRET_PREFIX/hubspot/token`, and the rest are ordinary environment
   variables on the function. The GitHub Actions workflow passes only Jira's
   secrets today; add these there if you use it.
5. **Prove it on a sandbox ticket.** It sends a real reply, so open the ticket by
   emailing your own shared inbox from an address you own:

   ```bash
   TRACKER=hubspot CONFORMANCE_KEY=DESK-<ticket id> ops/tracker/conformance.sh
   ```

## How the contract maps

| Contract | HubSpot |
|---|---|
| key | `DESK-<ticket id>`; escalations are `DELIV-<ticket id>` |
| status | the pipeline stage's name |
| public comment | a reply in the ticket's inbox conversation, sent as the bot's user |
| internal comment | a note on the ticket |
| phone call | read as an internal comment, by `call-<call id>` |
| account id | a HubSpot actor id: `A-<user id>`, `V-<contact id>` |
| escalate | a new ticket in the escalation pipeline, associated with the first |
| link-url | a note holding the link, added once |

## What bites

- **A ticket may have no conversation.** One made from a phone call, or by hand,
  has nowhere to send a reply. A public comment there fails and says nothing was
  sent. It never becomes an internal note: that would look like an answer.
- **Any number finds some ticket.** HubSpot ids are account-wide. The adapter
  checks the ticket's pipeline on every call, so a key can't reach a ticket this
  desk was not given.
- **The conversation list is checked, not trusted.** It is filtered by ticket,
  and every thread that comes back is checked against the ticket again. If the
  filter were ever ignored, a reply would go to another customer.
- **A public reply goes to one person**: whoever wrote the newest customer
  message, on the channel they used. People on CC are not copied. HubSpot's API
  cannot send WhatsApp messages.
- **Accepted is not delivered.** The adapter reads the reply back and fails if
  HubSpot marks it failed. An email can still bounce later.
- **Search runs a few moments behind.** `count`, `claimable` and `recent` use
  search; everything about one ticket is read by id. In a live conformance run,
  `claimable` or `recent` can miss a change made a second earlier: run it again.
- **HubSpot reports no workflow.** `transitions` lists every other stage. If you
  set pipeline rules in HubSpot, it refuses the move itself.
- **A call counts only if it is attached to the ticket.** One saved on the contact
  alone is not in `comments`. Its author is the call, not the contact (a phone
  number does not prove who spoke) and not the bot, so a new call never makes a
  waiting ticket look answered. Its title and notes are read; the recording is
  not, nor is a transcript HubSpot stores apart from the notes.
- **Not read at all:** tasks, meetings, and email logged to the ticket from
  someone's own mailbox.
- **HubSpot does not start the runner.** `ops/agent/dispatch.py` is written for
  Jira's webhook. Run on a schedule, or add a HubSpot workflow that calls it.

## What is not proven yet

- Whether every kind of HubSpot token can hold the conversation scopes. If yours
  can't, reading and replying fail with a 403.
- That a reply sent through the API reads back with the bot's user as its sender.
  The conformance test checks internal notes for this, not replies.
- Delivery on each channel. Try one real reply per channel you use.
