# The ticket agent — ONE image, TWO targets.
#
#   container   ENTRYPOINT entrypoint.sh       repo bind-mounted at /repo, git pull per tick
#   serverless  ImageConfig -> lambda-bootstrap.sh, repo BAKED at /repo (no .git)
#
# The target is chosen by the function's ImageConfig.EntryPoint, NOT by a
# separate build — which is what keeps "move this onto our own hardware next" a
# config change rather than a rewrite.
#
# BUILD CONTEXT IS THE REPO ROOT, not this directory:
#   docker build -f ops/agent/Dockerfile .
# The root .dockerignore trims the checkout to the few MB the agent reads.
#
# Pin the base image to whatever your platform tier runs, and check that before
# "upgrading" it. The original pinned Debian bookworm specifically because it
# ships the same PHP the hosting platform ran, which is why the CLI behaved the
# same in the container as on a laptop. That is also why the serverless target
# does NOT use a cloud vendor's base image: it would trade away that parity for
# a runtime client replaceable with 40 lines of curl.
# Pinned by digest: a tag can be repointed under you. Bump deliberately.
FROM node:22-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      gh \
      git \
      jq \
      make \
      openssh-client \
      openssl \
      python3 \
      python3-boto3 \
      python3-yaml \
 && rm -rf /var/lib/apt/lists/*

# Deliberately UNPINNED: the agent CLI moves fast. The cost is that a tool's
# NAME can change under you at the next build, and a permission entry that no
# longer matches fails CLOSED and silently — which is why
# claude-settings.json lists both spellings of the subagent tool.
# Pinned: the agent's permission names and flags change between releases, and
# an unmatched permission entry fails closed and silently. Bump deliberately,
# then run the smoke test. Keep in step with .github/workflows/ticket-agent.yml.
ARG CLAUDE_CODE_VERSION=2.1.337
RUN npm install -g @anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}

# ── Shell tier ────────────────────────────────────────────────────────────────
# Host keys baked at BUILD time. This is deliberately NOT
# StrictHostKeyChecking=no: an unattended agent holding production credentials
# must not accept an unknown host key.
#
# ssh config lives SYSTEM-WIDE, not in a home directory, because the two targets
# run as DIFFERENT users and only one of them is predictable:
#
#   container   root
#   serverless  an arbitrary sandbox uid — the platform IGNORES the image's USER
#
# Anything under a mode-700 /root is therefore invisible there: ssh silently
# skips the unreadable config, falls back to a home directory that does not
# exist, and the platform CLI reports only a generic "cannot connect".
# /etc/ssh is world-readable, so both users see the same setup.
#
# ssh_known_hosts is OpenSSH's default GlobalKnownHostsFile, so host keys need
# no config at all.
ARG SHELL_TIER_HOSTS=""
RUN if [ -n "$SHELL_TIER_HOSTS" ]; then \
      ssh-keyscan -t ed25519,rsa $SHELL_TIER_HOSTS >> /etc/ssh/ssh_known_hosts \
      && chmod 644 /etc/ssh/ssh_known_hosts; \
    fi

# PREPENDED, not appended: ssh_config is first-match-wins, so a `Host *` block
# earlier in the file would beat this one. A platform CLI that shells out to
# plain ssh with no -i makes this the only way to make the key discoverable.
# /tmp is the one path writable by both targets; the runner drops the key there
# from the secret store.
RUN printf '%s\n' \
      'Host *' \
      '  IdentityFile /tmp/.ssh/agent_key' \
      '  IdentitiesOnly yes' \
      '  StrictHostKeyChecking yes' \
      '' \
    | cat - /etc/ssh/ssh_config > /tmp/ssh_config.new \
 && mv /tmp/ssh_config.new /etc/ssh/ssh_config \
 && chmod 644 /etc/ssh/ssh_config

# ponytail: runs as root. The container is ephemeral (--rm) and the mounted key
# is read-only, so the blast radius is one tick. Switch to a non-root USER if
# this ever runs anything but the queue skill — and budget time for uid mapping
# on bind mounts, which is the reason it is not done here.
#
# ⚠️ If your platform CLI refuses to run as root, set its allow-root flag HERE.
# One real CLI did, and because it was invoked through an SSH alias it failed
# LOCALLY before dispatching — then the purge target swallowed the message via
# its own 2>/dev/null, so the purge reported success while doing nothing at all.
# ENV PLATFORM_CLI_ALLOW_ROOT=1

COPY ops/agent/entrypoint.sh       /usr/local/bin/entrypoint.sh
COPY ops/agent/lambda-bootstrap.sh /usr/local/bin/lambda-bootstrap.sh
COPY ops/agent/lambda-run.sh       /usr/local/bin/lambda-run.sh
RUN chmod +x /usr/local/bin/entrypoint.sh \
             /usr/local/bin/lambda-bootstrap.sh \
             /usr/local/bin/lambda-run.sh

# The flow, baked. Only what the agent actually READS — submodules and local
# artefacts are excluded by the root .dockerignore. On the container target this
# is shadowed by the bind mount, so one image serves both.
COPY CLAUDE.md Makefile /repo/
COPY .claude /repo/.claude
COPY docs    /repo/docs
COPY ops     /repo/ops
COPY wiki    /repo/wiki
# scripts/ is NOT optional: .claude/settings.json registers PreToolUse hooks
# that live there. Without the files the hook command fails and EVERY Edit and
# Write is refused — silently, as far as the agent's output is concerned. Found
# on a run that could not write its knowledge note and had to report it blocked.
COPY scripts /repo/scripts
COPY bin     /repo/bin

# The serverless target bakes the repo, so there is no `git pull` to prove
# freshness. Stamping the source commit is what replaces it: the runner logs
# this on every invocation, so a skill that has drifted from the default branch
# is VISIBLE instead of silent. Pass it at build time:
#   --build-arg AGENT_REPO_SHA="$(git rev-parse --short HEAD)"
ARG AGENT_REPO_SHA=unknown
ENV AGENT_REPO_SHA=${AGENT_REPO_SHA}

# The serverless filesystem is read-only except /tmp, and the agent CLI writes
# config and cache under $HOME. Without this it fails on a read-only mkdir.
ENV HOME=/tmp

WORKDIR /repo
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
