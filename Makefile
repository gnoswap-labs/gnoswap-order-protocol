ROOT        := $(shell pwd)
TMP_DIR     ?= $(ROOT)/tmp
GNO_DIR     ?= $(TMP_DIR)/gno
GNOSWAP_DIR ?= $(TMP_DIR)/gnoswap
GNO         ?= $(TMP_DIR)/bin/gno

# Pinned toolchain. `make init` checks out exactly these versions (commit SHA,
# tag, or branch) and builds the gno CLI from GNO_VERSION.
GNO_REPO        ?= https://github.com/gnoswap-labs/gno.git
GNO_VERSION     ?= master
GNOSWAP_REPO    ?= https://github.com/gnoswap-labs/gnoswap.git
GNOSWAP_VERSION ?= main

SHELL_GNOROOT := $(GNOROOT)
export GNOROOT := $(GNO_DIR)

EXAMPLES_DIR := $(GNO_DIR)/examples

P_PKG        := gno.land/p/gnoswap/dca_order/v0
R_PKG        := gno.land/r/gnoswap/dca_order
R_IMPL_PKG   := gno.land/r/gnoswap/dca_order/impl/v0
SCENARIO_PKG := gno.land/r/gnoswap/scenario/dca_order
UNIT_PKGS    := $(P_PKG) $(R_PKG) $(R_IMPL_PKG)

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
	@$(LOGRUN) unit $(GNO_TEST) $(addprefix ./,$(UNIT_PKGS))

.PHONY: test-pkg
test-pkg: check-env setup ## Run tests of one package (PKG=gno.land/..., RUN=<regex>)
	@test -n "$(PKG)" || { echo "usage: make test-pkg PKG=$(R_IMPL_PKG) [RUN=TestX]"; exit 1; }
	@$(LOGRUN) pkg-$(subst /,_,$(PKG)) $(GNO_TEST) ./$(PKG)

.PHONY: test-scenario
test-scenario: check-env setup ## Run scenario filetests one by one with their logs (RUN=<file regex>)
	@GNO=$(GNO) GNO_DIR=$(GNO_DIR) GNO_FLAGS="$(GNO_LOG_FLAGS)" $(LOGRUN) scenario bash misc/scenario/run.sh '$(RUN)'

.PHONY: update-scenario
update-scenario: check-env setup ## Rewrite scenario filetest golden output (review the diff!)
	@$(LOGRUN) update-scenario $(GNO_TEST) --update-golden-tests ./$(SCENARIO_PKG)

.PHONY: test-integration
test-integration: check-env setup ## Run txtar integration tests with full node logs (TEST=<name> for one)
	@$(LOGRUN) integration bash misc/integration/run.sh $(TEST)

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
	@$(GNO) fmt -imports=false -w ./contracts/... ./tests/scenario/...

.PHONY: fmt-check
fmt-check: check-env ## Fail if any .gno source is not formatted
	@$(GNO) fmt -imports=false -diff ./contracts/... ./tests/scenario/...

.PHONY: lint
lint: check-env setup ## Lint local packages
	@cd $(EXAMPLES_DIR) && $(GNO) lint $(addprefix ./,$(UNIT_PKGS))

##@ Misc

.PHONY: clean
clean: ## Remove tmp/ (pinned checkouts, gno CLI, IDE GNOROOT)
	@rm -rf $(TMP_DIR)

.PHONY: clean-logs
clean-logs: ## Remove saved test logs
	@rm -rf $(LOG_DIR)

.PHONY: help
help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"; printf "Usage: make \033[36m<target>\033[0m\n"} \
		/^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2 } \
		/^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) }' $(MAKEFILE_LIST)
