# The agent's own command surface.
#
# Why a Makefile at all, when most targets are one line: `make preflight` is
# allowlistable, greppable, and the same string in the skill, the docs, the CI
# job and a human's terminal. A target is an INTERFACE — once the skill says
# `make preflight`, the implementation behind it can change without touching
# the procedure.

SHELL := /bin/bash
.DEFAULT_GOAL := help

# AGENT_NAME, ECR_REPO, AWS_REGION, … all live in exactly one place. Bash reads
# it: make cannot, and `include` turned every "${X:-default}" into a literal "".
$(foreach v,$(shell sed -nE 's/^([A-Z_]+)=.*/\1/p' ops/agent/config.sh),\
  $(eval export $(v) := $(shell . ops/agent/config.sh; printf '%s' "$$$(v)")))

.PHONY: help preflight preflight-json triage-test guard-test tracker-test demo demo-gif agent-build agent-smoke \
        agent-selftest agent-run agent-sweep agent-deploy agent-rollback \
        agent-logs wiki-verify wiki-sync wiki-sync-dry check-whitelabel test \
        progress-test platform-test bench bench-report bench-test

help: ## Show this help
	@grep -hE '^[a-z0-9-]+:.*?## ' $(MAKEFILE_LIST) \
	  | awk -F':.*?## ' '{printf "  \033[1m%-18s\033[0m %s\n", $$1, $$2}'

# ── Day to day ────────────────────────────────────────────────────────────────

preflight: ## Check every channel before any work (ALWAYS run this first)
	@ops/queue/preflight.sh

preflight-json: ## Same, machine-readable
	@ops/queue/preflight.sh --json

triage-test: ## Self-test the triage classifier against its own corpus
	@ops/queue/triage.py --selftest

progress-test: ## Self-test the progress log's re-checkability rule
	@ops/agent/progress.sh --selftest

demo: ## The three outcomes that matter, against a mock Jira, no accounts needed
	@scripts/demo/run.sh

demo-gif: ## Re-render docs/demo.gif from the real `make demo` output (needs Pillow)
	@python3 scripts/demo/gif.py

guard-test: ## Self-test the agent's guard hook against its attack cases
	@scripts/hooks/guard-secrets.py --selftest

platform-test: ## What platform-api sends and refuses, against a stub curl
	@scripts/platform-api-test.sh

tracker-test: ## The tracker contract's conformance test, on the files AND Jira adapters
	@scripts/tracker-conformance.sh

# ── Which model, which harness ────────────────────────────────────────────────

bench: ## Replay known tickets against a model: make bench ARGS="--model NAME -n 3"
	@ops/bench/bench.py $(ARGS)

bench-report: ## Compare what has been run so far, and pick one
	@ops/bench/bench.py --report

bench-test: ## Self-test the benchmark and its cases (no model)
	@ops/bench/bench.py --selftest

# ── The unattended runner ─────────────────────────────────────────────────────

agent-build: ## Build the agent image locally
	docker build --platform linux/$(AGENT_IMAGE_ARCH) \
	  --build-arg AGENT_REPO_SHA=$$(git rev-parse --short HEAD) \
	  --build-arg SHELL_TIER_HOSTS=$(SHELL_TIER_HOST) \
	  -t $(AGENT_NAME):local -f ops/agent/Dockerfile .

agent-smoke: ## Prove the image is sound (no cloud, no credentials)
	@ops/agent/image-smoke.sh $(AGENT_NAME):local

agent-selftest: ## Run the deployed agent's preflight — claims nothing, writes nothing
	@aws lambda invoke --function-name $(AGENT_NAME) --region $(AWS_REGION) \
	  --payload "$$(printf '%s' '{"selftest":true}' | base64)" \
	  --no-cli-pager /dev/stdout | jq .

agent-run: ## Run the deployed agent on one ticket: make agent-run TICKET=DESK-123
	@test -n "$(TICKET)" || { echo "usage: make agent-run TICKET=$(DESK_PROJECT)-123"; exit 2; }
	@aws lambda invoke --function-name $(AGENT_NAME) --region $(AWS_REGION) \
	  --payload "$$(printf '{"ticket":"%s"}' '$(TICKET)' | base64)" \
	  --no-cli-pager /dev/stdout | jq .

agent-sweep: ## Run the queue-wide sweeps (the things nothing triggers)
	@aws lambda invoke --function-name $(AGENT_NAME) --region $(AWS_REGION) \
	  --payload "$$(printf '%s' '{"sweep":true}' | base64)" \
	  --no-cli-pager /dev/stdout | jq .

agent-deploy: ## Build, smoke, push, deploy, self-test, roll back on failure
	@ops/agent/deploy-lambda.sh

agent-rollback: ## Point the function back at the previous image
	@ops/agent/deploy-lambda.sh --rollback

agent-logs: ## Tail the deployed agent's logs
	@aws logs tail /aws/lambda/$(AGENT_NAME) --follow --region $(AWS_REGION)

# ── Wiki ──────────────────────────────────────────────────────────────────────

wiki-verify: ## Structure check: index drift, broken local links, page count
	@python3 scripts/wiki-verify.py

wiki-sync: ## Regenerate the generated pages from their source YAML
	@echo "ponytail: wire this up when you add your first generated page."
	@echo "The pattern: one YAML under ops/, one page under wiki/, this target in"
	@echo "between, and scripts/hooks/guard-generated-pages.py refusing hand edits."

wiki-sync-dry: ## Preview what wiki-sync would write
	@$(MAKE) --no-print-directory wiki-sync

# ── Whitelabel ────────────────────────────────────────────────────────────────

check-whitelabel: ## Fail if a client identifier has leaked into this repo
	@scripts/check-whitelabel.sh

test: triage-test progress-test guard-test platform-test tracker-test bench-test wiki-verify check-whitelabel ## Everything that runs without credentials
	@echo "all local checks passed"
