# Contributing

Thanks for reading this far. Here's how this repo is run, so you know what to
expect before you spend time on a pull request.

## What this repo is

A **reference implementation**, maintained best-effort by the Island Pitch crew.
It is the pattern we run on our own client service desks, with every
client-specific piece removed. It's not a product, and nobody is on call for it.

## What we'll gladly take

- **Bug reports with a reproduction**, above all anything that lets the agent
  report success without evidence. That's the failure this repo exists to stop.
- **Fixes to the helpers in `ops/`** that come with a self-test case.
- **Docs fixes**: a step that didn't work, a claim the code doesn't back up.
- **Security reports**: please use [SECURITY.md](SECURITY.md), not an issue.

## What we'll usually say no to

- **Adapters for other trackers, runners or clouds.** The platform layer is one
  directory (`ops/platform/`) so that a fork can swap it. Forks are welcome, and
  we'll link good ones from the README.
- **Features the unattended agent would use to act on its own.** Anything that
  widens what the agent may do unattended needs a strong case and a test.
- **Support for your deployment.** Ask in Discussions; others may have hit the
  same thing.

## Before you open a pull request

```bash
make test                                   # self-tests, wiki check, leak scan
git ls-files '*.sh' | xargs shellcheck -S warning
```

Both run in CI on every pull request. Keep changes small and say *why* in the
description. A helper that changes behaviour should refuse loudly when misused
(non-zero exit, clear message), not warn and carry on. See
[docs/TOOLING.md](docs/TOOLING.md).

**Never commit client data.** No real names, hostnames, ticket text, prices or
counts. If you fork this for a client, keep their identifiers in a gitignored
`.whitelabel-deny` (see [docs/FORK-A-CLIENT.md](docs/FORK-A-CLIENT.md)).

## Conduct

This project follows the [Code of Conduct](CODE_OF_CONDUCT.md).
