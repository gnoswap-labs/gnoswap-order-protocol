# Contributing

Development setup and verification for GnoSwap Order Protocol. For a project
overview, see [README.md](README.md).

## Prerequisites

- Go, with automatic toolchain downloads enabled for the Gno checkout's `go.mod`
- Python 3.8+
- Git, GNU Make, and Bash

The tooling builds its own `gno` executable from the pinned
[Gno](https://github.com/gnolang/gno) release. A separately installed
`gno` executable is not required.

## Getting Started

Run commands from the repository root:

```sh
make help
make init GNOSWAP_VERSION=test/allow-protocol-fee
make test
```

`make init` checks out Gno and GnoSwap, builds `tmp/bin/gno`, then runs
`make setup` to link dependencies and any available local sources into
`tmp/gno/examples/gno.land`.

The order execution-fee path requires a GnoSwap revision whose
`protocol_fee.AddToProtocolFee` accepts order realms as callers. The setup command
above selects the compatibility branch documented for order fee collection.
Use a verified compatible commit SHA for reproducible builds.

### Dependency Versions

Defaults are defined in the [Makefile](Makefile):

| Variable | Default |
| --- | --- |
| `GNO_REPO` | `https://github.com/gnolang/gno.git` |
| `GNO_VERSION` | `v1.9.0` (Gno.land mainnet release; Renovate updates the tag) |
| `GNOSWAP_REPO` | `https://github.com/gnoswap-labs/gnoswap.git` |
| `GNOSWAP_VERSION` | `main` |
| `GNO_DIR` / `GNOSWAP_DIR` / `GNO` | `tmp/gno` / `tmp/gnoswap` / `tmp/bin/gno` |

Versions may be commit SHAs, tags, or branches. `GNO_VERSION` defaults to the
Gno release tag mainnet runs so that Renovate can update it; CI resolves the tag
to its commit and uses that commit for its cache key. For other pins that must
not move, specify commit SHAs. Branch names are resolved on the first initialization and reused;
`make init FORCE=1` fetches and rebuilds even when the version names match.
Resolved commits are recorded in `tmp/.bootstrap/<repo>.version`.

The Makefile also reads a Git-ignored `.env`. To persist a local dependency
selection, add or update this entry without replacing unrelated settings:

```dotenv
GNOSWAP_VERSION=test/allow-protocol-fee
```

Command-line Make variables override `.env` values. The table above lists
Makefile fallback defaults, not a guarantee that GnoSwap `main` supports the order
fee-collection path.

> `make setup` resets the dependency checkouts with `git reset --hard` and
> `git clean -fdx`. Every contract test target runs setup first. Do not keep work
> you need to preserve in `tmp/gno` or `tmp/gnoswap`.

### Editor Setup

With the [Gno extension](https://marketplace.visualstudio.com/items?itemName=harry-hov.gno)
and `gnopls` installed:

```sh
make setup-ide
```

Reload the editor or run **Gno: Restart Language Server**. This command creates an
IDE-only `tmp/ide/gnoroot` and writes its path to `gno.gnoroot` in the ignored
`.vscode/settings.json`. Local packages are discovered through `gnowork.toml`,
not duplicated in the IDE mirror. An editor environment variable named `GNOROOT`
overrides the extension setting.

## Testing

These commands use the repository's built Gno CLI and linked dependency tree.
Package targets discover contract and scenario modules from `gnomod.toml` files.
Every contract test target runs `make setup` first.

### Run Package Tests

```sh
make test-unit
make test-pkg PKG=gno.land/r/gnoswap/order/dca/impl/v0
make test-pkg PKG=gno.land/r/gnoswap/order/limit/impl/v0
```

Add `RUN=<regex>` to filter unit tests in the selected packages.

### Run Scenario Tests

```sh
make test-scenario
```

`RUN=<file-regex>` filters scenario file names. `make update-scenario` rewrites
filetest golden output; review those changes before accepting them.

### Run Integration Tests

```sh
make list-integration
make test-integration
```

Use `TEST=<name>` with a name returned by `make list-integration` to run one txtar
test. These tests use an in-process Gno.land node and `gnokey` transactions;
Docker is not required by this runner.

```sh
make test-integration TEST=order_dca_lifecycle
make test-integration TEST=order_limit_wallet_creation
```

The runner executes selected txtars in parallel. `PARALLEL=N` limits concurrency,
`SEQ=1` runs sequentially, and `TIMEOUT=D` sets the overall timeout (default
`60m`). `UPDATE=1` rewrites expected txtar output; review changes before accepting.

### Other Commands

| Command | Scope |
| --- | --- |
| `make test` | Unit and scenario tests |
| `make test-all` | Unit, scenario, and integration tests |
| `make lint` | Lint the configured local packages |
| `make fmt-check` | Print formatting differences |
| `make fmt` | Format contract and scenario sources in place |
| `make lint-whitespace` | Check Gno statement spacing with WSL v5 |
| `make fmt-whitespace` | Fix Gno statement spacing in place |

### Continuous Integration

[CI](.github/workflows/ci.yml) runs formatting, whitespace, unit, scenario, and
txtar checks for pull requests and pushes to non-`main` branches. Pushes to
`main` run formatting and whitespace checks. The shared toolchain job resolves
dependency versions to commits and caches checkouts and the built Gno CLI.

CI selects `GNOSWAP_VERSION` from the repository Actions variable, falling back
to `main`. Keep that selection compatible with the order fee-collection path;
local `.env` values are not available in a clean CI checkout. Failed test jobs
upload their `logs/` output.

### Test Logs

Test output is printed to the terminal and saved as
`logs/<target>-<YYYYmmdd-HHMMSS>.log`, with a `<target>-latest.log` symlink.

| Option | Effect |
| --- | --- |
| `VERBOSE=0` | Disable verbose unit-test output and scenario `println` output |
| `EVENTS=1` | Print unit-test events; filetests use their `// Events:` blocks |
| `METRICS=1` | Request Gno runtime metrics for unit and scenario tests |
| `NO_LOG=1` | Disable log files |
| `LOG_DIR=<dir>` | Override the log directory |

Run `make help` for the full target list.

## Submitting Changes

- Keep changes focused and follow existing repository and GnoSwap contract patterns.
- Exercise the affected tooling command or the relevant contract tests. Include the
  commands and results in the pull request, and state any missing-source or
  toolchain limitations. An empty test list is not a passing contract suite.
- Review any golden-output changes; do not regenerate expected output just to
  accept a failure.
- Do not commit generated toolchains, logs, editor settings, or machine-specific
  paths.
- Update affected documentation when the task calls for it. Keep setup and testing
  instructions in this guide rather than duplicating them in the README.
