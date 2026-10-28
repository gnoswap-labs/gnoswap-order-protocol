-include .env

ROOT        := $(shell pwd)
TMP_DIR     ?= $(ROOT)/tmp
GNO_DIR     ?= $(TMP_DIR)/gno
GNOSWAP_DIR ?= $(TMP_DIR)/gnoswap
GNO         ?= $(TMP_DIR)/bin/gno

# Pinned toolchain. `make init` checks out these exact source revisions by default;
# override GNO_VERSION/GNOSWAP_VERSION only when intentionally testing another revision.
GNO_REPO        ?= https://github.com/gnoswap-labs/gno.git
GNO_VERSION     ?= $(E2E_GNO_COMMIT)
GNOSWAP_REPO    ?= https://github.com/gnoswap-labs/gnoswap.git
GNOSWAP_VERSION ?= $(E2E_GNOSWAP_COMMIT)

E2E_GNO_COMMIT     := 07e44776c26187830b7dcbd2454991b5a1960378
E2E_GNOSWAP_COMMIT := 0a19202f0293cb8470a6d996fbf1b13df29d7227
E2E_LOG_DIR       ?= $(ROOT)/logs/e2e

# DCA keeper (gnoswap-order-service) built inside the E2E image. No image is
# published, so the E2E checks out this source; KEEPER_VERSION also accepts a
# branch or tag, e.g. KEEPER_VERSION=feat/implements-dca-keeper.
KEEPER_REPO       ?= https://github.com/gnoswap-labs/gnoswap-order-service.git
E2E_KEEPER_COMMIT := 4af3ce6c7e4a5fede48f3cf0adfd49608f936939
KEEPER_VERSION    ?= $(E2E_KEEPER_COMMIT)

SHELL_GNOROOT := $(GNOROOT)
export GNOROOT := $(GNO_DIR)

EXAMPLES_DIR := $(GNO_DIR)/examples

# Packages are discovered from gnomod.toml files, so targets work
# whichever packages the branch contains (none included).
UNIT_PKGS     := $(shell python3 misc/setup/setup.py --list-packages)
SCENARIO_PKGS := $(shell python3 misc/setup/setup.py --list-packages --scenario)
FMT_DIRS      := $(strip $(foreach d,contracts tests/scenario,$(if $(wildcard $(d)),./$(d)/...)))
WSL_PATHS     := $(strip $(foreach d,contracts tests/scenario,$(if $(wildcard $(d)),$(ROOT)/$(d))))

# Test logs are shown by default and saved to logs/ (see misc/logrun).
#   VERBOSE=0  hide per-test lines and scenario println output
#   EVENTS=1   print emitted events      METRICS=1  print gas/memory/cpu metrics
#   NO_LOG=1   do not write log files
VERBOSE ?= 1
LOG_DIR ?= $(ROOT)/logs
LOGRUN  := LOG_DIR=$(LOG_DIR) bash $(ROOT)/misc/logrun/logrun.sh

GNO_LOG_FLAGS  = $(if $(filter 1,$(VERBOSE)),-v) $(if $(filter 1,$(EVENTS)),-print-events) \
	$(if $(filter 1,$(METRICS)),-print-runtime-metrics)
GNO_TEST_FLAGS = $(GNO_LOG_FLAGS) $(if $(RUN),-run '$(RUN)')
GNO_TEST = $(GNO) test -C $(EXAMPLES_DIR) $(GNO_TEST_FLAGS)

.DEFAULT_GOAL := help

##@ Setup

.PHONY: init
init: ## Check out pinned gno + GnoSwap, build the gno CLI, then run setup (GNO_VERSION, GNOSWAP_VERSION, FORCE=1)
	@TMP_DIR=$(TMP_DIR) GNO_REPO=$(GNO_REPO) GNO_VERSION=$(GNO_VERSION) \
		GNOSWAP_REPO=$(GNOSWAP_REPO) GNOSWAP_VERSION=$(GNOSWAP_VERSION) \
		bash misc/bootstrap/bootstrap.sh
	@$(MAKE) --no-print-directory setup

.PHONY: setup
setup: check-env ## Reset tmp/gno + tmp/gnoswap to their pinned commits, then relink packages and txtar tests
	@python3 misc/setup/setup.py --gno $(GNO_DIR) --gnoswap $(GNOSWAP_DIR)
	@if [ -d $(TMP_DIR)/ide/gnoroot ]; then python3 misc/ide/setup.py --gno $(GNO_DIR) --mirror-only; fi

.PHONY: setup-ide
setup-ide: setup ## Configure VS Code / Cursor gnopls to resolve GnoSwap imports (writes .vscode/settings.json)
	@IDE_SHELL_GNOROOT="$(SHELL_GNOROOT)" python3 misc/ide/setup.py --gno $(GNO_DIR)

.PHONY: check-env
check-env:
	@test -x $(GNO) || { echo "error: $(GNO) not found, run 'make init'"; exit 1; }
	@test -d $(GNOSWAP_DIR)/contract || { echo "error: $(GNOSWAP_DIR) not found, run 'make init'"; exit 1; }

##@ Test

.PHONY: test
test: test-unit test-scenario ## Run unit and scenario tests

.PHONY: test-unit
test-unit: check-env setup ## Run unit tests of p/ and r/ packages (RUN=<regex>)
ifeq ($(strip $(UNIT_PKGS)),)
	@echo "no packages under contracts/"
else
	@$(LOGRUN) unit $(GNO_TEST) $(addprefix ./,$(UNIT_PKGS))
endif

.PHONY: test-pkg
test-pkg: check-env setup ## Run tests of one package (PKG=gno.land/..., RUN=<regex>)
	@test -n "$(PKG)" || { echo "usage: make test-pkg PKG=gno.land/... [RUN=TestX]"; exit 1; }
	@$(LOGRUN) pkg-$(subst /,_,$(PKG)) $(GNO_TEST) ./$(PKG)

.PHONY: test-scenario
test-scenario: check-env setup ## Run scenario filetests one by one with their logs (RUN=<file regex>)
	@GNO=$(GNO) GNO_DIR=$(GNO_DIR) GNO_FLAGS="$(GNO_LOG_FLAGS)" $(LOGRUN) scenario bash misc/scenario/run.sh '$(RUN)'

.PHONY: update-scenario
update-scenario: check-env setup ## Rewrite scenario filetest golden output (review the diff!)
	@$(foreach p,$(SCENARIO_PKGS),$(LOGRUN) update-scenario $(GNO_TEST) --update-golden-tests ./$(p) &&) true

.PHONY: test-integration
test-integration: check-env setup ## Run txtar integration tests in parallel with full node logs (TEST=<name> for one, PARALLEL=N, SEQ=1, TIMEOUT=D)
	@$(LOGRUN) integration bash misc/integration/run.sh $(TEST)

.PHONY: init-keeper
init-keeper: ## Check out the DCA keeper source at KEEPER_VERSION into tmp/order-service
	@TMP_DIR=$(TMP_DIR) GNO_REPO=$(GNO_REPO) GNO_VERSION=$(GNO_VERSION) \
		GNOSWAP_REPO=$(GNOSWAP_REPO) GNOSWAP_VERSION=$(GNOSWAP_VERSION) \
		KEEPER_REPO=$(KEEPER_REPO) KEEPER_VERSION=$(KEEPER_VERSION) \
		bash misc/bootstrap/bootstrap.sh

.PHONY: test-e2e
test-e2e: init-keeper ## Run the DCA E2E suite with the live keeper and the DCA node fixtures in Docker (SCENARIO=<a,b>, TEST=<fixture>)
	@E2E_GNO_COMMIT='$(E2E_GNO_COMMIT)' E2E_GNOSWAP_COMMIT='$(E2E_GNOSWAP_COMMIT)' \
		E2E_KEEPER_REPO='$(KEEPER_REPO)' E2E_KEEPER_VERSION='$(KEEPER_VERSION)' \
		E2E_LOG_DIR='$(E2E_LOG_DIR)' E2E_SCENARIO='$(SCENARIO)' E2E_TEST='$(TEST)' \
		bash $(ROOT)/tests/e2e/run.sh

.PHONY: list-integration
list-integration: ## List txtar integration test names
	@python3 misc/setup/setup.py --list-tests

.PHONY: test-all
test-all: test test-integration ## Run unit, scenario, and integration tests

##@ Code quality

# -imports=false: import resolution runs outside the linked examples tree and
# would drop GnoSwap imports it cannot find.
.PHONY: fmt
fmt: check-env ## Format .gno sources
	@$(if $(FMT_DIRS),$(GNO) fmt -imports=false -w $(FMT_DIRS),echo "no .gno sources")

.PHONY: fmt-check
fmt-check: check-env ## Fail if any .gno source is not formatted
	@$(if $(FMT_DIRS),$(GNO) fmt -imports=false -diff $(FMT_DIRS),echo "no .gno sources")

.PHONY: lint-whitespace fmt-whitespace
lint-whitespace: ## Check statement spacing in .gno sources with WSL v5
	@$(if $(WSL_PATHS),cd misc/wsl && go run . $(WSL_PATHS),echo "no .gno sources")

fmt-whitespace: ## Fix statement spacing in .gno sources with WSL v5
	@$(if $(WSL_PATHS),cd misc/wsl && go run . -fix $(WSL_PATHS),echo "no .gno sources")

.PHONY: lint
lint: check-env setup lint-whitespace ## Lint local packages and check statement spacing
	@$(if $(strip $(UNIT_PKGS)),cd $(EXAMPLES_DIR) && $(GNO) lint $(addprefix ./,$(UNIT_PKGS)),echo "no packages under contracts/")

##@ Misc

.PHONY: clean
clean: ## Remove tmp/ (pinned checkouts, gno CLI, IDE GNOROOT)
	@rm -rf $(TMP_DIR)

.PHONY: clean-logs
clean-logs: ## Remove saved test logs
	@rm -rf $(LOG_DIR)

# print-VAR prints a make variable, e.g. `make -s print-GNO_VERSION`.
print-%:
	@echo '$($*)'

.PHONY: help
help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"; printf "Usage: make \033[36m<target>\033[0m\n"} \
		/^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2 } \
		/^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) }' $(MAKEFILE_LIST)
