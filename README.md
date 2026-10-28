# GnoSwap DCA Order

Dollar-cost averaging (DCA) orders for [GnoSwap](https://github.com/gnoswap-labs/gnoswap) on gno.land.

A user escrows `amountPerExecution * totalExecutions` of a token and the realm sells
`amountPerExecution` of it through the GnoSwap router every `interval` seconds.
Rounds are executed by permissionless keepers; the bought token accrues to the order
and can be claimed at any time.

## Contents

- [Design](#design)
- [Public API](#public-api)
- [Project layout](#project-layout)
- [Getting started](#getting-started)
- [Testing](#testing)
- [Deployment](#deployment)

## Design

### Packages

| Package        | Path                                   | Role                                                                                                                                                                                                                                   |
| -------------- | -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Pure package   | `gno.land/p/gnoswap/dca_order/v0`      | Immutable domain types (`Order`, `Group`, `RoundMark`, `Config`), the proxy/implementation interfaces (`IDCAOrder`, `IDCAOrderStore`), and stateless helpers: round scheduling, Q128 accumulator math, fee math, B+tree key encodings. |
| Proxy realm    | `gno.land/r/gnoswap/dca_order`         | Permanent entry point. Owns the KV store, escrowed funds, and the upgrade switch.                                                                                                                                                      |
| Implementation | `gno.land/r/gnoswap/dca_order/impl/v0` | Business logic behind the proxy. Registers itself with the proxy at `init`.                                                                                                                                                            |

The proxy follows the GnoSwap upgrade pattern:

```
User / Keeper ──► r/gnoswap/dca_order (proxy, permanent)
                     │  getImplementation()
                     ▼
                  r/gnoswap/dca_order/impl/v0 (implementation)
                     │  IDCAOrderStore
                     ▼
                  KV store owned by the proxy (shared by every version)
```

Types and interfaces shared by the proxy and every implementation live in the
immutable `p/gnoswap/dca_order/v0` package, so a new implementation (e.g.
`impl/v1`) compiles against exactly the same definitions as the stored state.

`UpgradeImpl` (admin or governance) switches to another registered version. State
added by later versions goes through the store's `Extension` accessors, because the
proxy's typed accessors cannot change after deployment.

### Group accumulator

Orders that sell the same token in the same pool at the same interval share a
**group** (`<poolPath>:<zeroForOne 1|0>:<interval>`). One round sells the sum of the
active orders' `amountPerExecution` in a single router swap, so execution cost does
not grow with the number of orders.

Each round adds `amountOut * 2^128 / amountIn` to the group accumulator `accX128`.
An order joining at round `r0` stores the current accumulator as its debt and owns

```
amountPerExecution * (acc(min(round, endRound)) - accDebtX128) / 2^128
```

of output. When the last round of some orders executes, a per-round **mark**
snapshots the accumulator and removes their rate from the group, so finished orders
settle without per-round history.

### Lifecycle

1. **CreateOrder** – pulls `total + creationFee` from the caller (approve
   `Address()` first) and joins the group. A new or idle group can run immediately.
2. **ExecuteGroup** – anyone may run a group once `nextExecutionAt` has passed.
   Late execution skips missed slots and keeps the cadence. The keeper can pass an
   `amountOutMin` quoted for `expectedAmountIn`; it is rescaled if the group rate
   changed before inclusion.
3. **Claim** – anyone may trigger; output always goes to the owner. The order is
   `COMPLETED` once every round has executed and everything is paid.
4. **CancelOrder** – owner only. Settles accrued output and refunds the input of
   unexecuted rounds. The prepaid creation fee is not refunded.

### Safety properties

- Checks-effects-interactions: round, schedule, and next rate are persisted before
  the router call; only the swap-dependent accumulator is written afterwards.
- An execution lock in the proxy store rejects re-entry into every state-changing
  entry point (and `UpgradeImpl`) during the swap.
- Swap results are verified against the realm's actual balance deltas.
- No standing router allowance is left on escrowed funds.
- Prepaid fees are tracked separately from order escrow; `WithdrawFee` never touches
  order funds.
- Halt scopes: create/execute require Router, Pool, and Withdraw to be active;
  claim/cancel require Withdraw.

## Public API

All entry points live on the proxy `gno.land/r/gnoswap/dca_order`.

| Function                                                                                          | Caller             | Description                                                         |
| ------------------------------------------------------------------------------------------------- | ------------------ | ------------------------------------------------------------------- |
| `CreateOrder(poolPath, tokenIn, interval, amountPerExecution, totalExecutions, maxFeeBps) uint64` | anyone             | Create an order. Reverts if the configured fee exceeds `maxFeeBps`. |
| `ExecuteGroup(groupID, expectedAmountIn, amountOutMin) (int64, int64)`                            | anyone             | Run the next round of a due group.                                  |
| `Claim(orderID) int64`                                                                            | anyone             | Pay accrued output to the order owner.                              |
| `CancelOrder(orderID) (int64, int64)`                                                             | owner              | Settle, refund unsold input, close.                                 |
| `SetCreationFeeBps(feeBps)`                                                                       | admin / governance | Creation fee in bps (max 1000).                                     |
| `SetOrderLimits(minAmountPerExecution, maxTotalExecutions)`                                       | admin / governance | Order size limits.                                                  |
| `WithdrawFee(tokenPath, recipient, amount)`                                                       | admin / governance | Withdraw prepaid creation fees.                                     |
| `UpgradeImpl(packagePath)`                                                                        | admin / governance | Switch implementation version.                                      |

Read-only getters (JSON values encode 64-bit integers as strings):
`GetOrderJSON`, `GetGroupJSON`, `GetConfigJSON`, `GetClaimable`, `GetPendingFee`,
`GetGroupIDs`, `GetExecutableGroups(cursor, count)`, `GetOrderIDsByOwner`,
`GetImplementationPackagePath`, `Address`.

Allowed intervals: `60` (minute), `3600` (hour), `86400` (day), `604800` (week),
`2592000` (30 days).

Events: `DCAGroupCreated`, `DCAOrderCreated`, `DCAGroupExecuted`, `DCAOrderClaimed`,
`DCAOrderCancelled`, `DCAConfigUpdated`, `DCAFeeWithdrawn`. Events carry the
accumulator state so indexers can compute claimable amounts without state queries.

<details>
<summary>Error codes</summary>

| Code                    | Meaning                                                      |
| ----------------------- | ------------------------------------------------------------ |
| `GNOSWAP-DCA-ORDER-000` | spoofed realm on a store write                               |
| `001` / `002`           | invalid pool / token not in pool                             |
| `003`                   | interval not allowed                                         |
| `004` / `005`           | invalid amount / number of executions                        |
| `006` / `007` / `008`   | order not found / not active / caller is not the owner       |
| `009` / `010`           | group not found / group not executable yet                   |
| `011`                   | swap result mismatch                                         |
| `012` / `013` / `014`   | invalid config / address / insufficient pending fee          |
| `015` / `016`           | invalid accounting state / overflow                          |
| `017` / `021`           | re-entrant call / upgrade during execution                   |
| `019`                   | creation fee exceeds the caller's `maxFeeBps`                |
| `020`                   | invalid cursor                                               |
| `022`                   | accrued output exceeds one transfer; claim before cancelling |

</details>

## Project layout

```
.
├── contracts/
│   ├── p/gnoswap/dca_order/v0/     # types, interfaces, pure helpers + unit tests
│   └── r/gnoswap/dca_order/        # proxy realm + unit tests
│       └── impl/v0/                # implementation + unit tests (mock store)
├── tests/
│   ├── scenario/dca_order/         # end-to-end filetests (*_filetest.gno)
│   └── integration/testdata/       # txtar tests on an in-process gno.land node
├── misc/
│   ├── bootstrap/bootstrap.sh      # clone gno + GnoSwap, build the gno CLI
│   ├── setup/setup.py              # link packages and txtar tests into the gno checkout
│   ├── ide/setup.py                # IDE-only GNOROOT + .vscode/settings.json for gnopls
│   ├── scenario/run.sh             # filetest runner (one file at a time, grouped logs)
│   ├── integration/run.sh          # txtar test runner
│   └── logrun/logrun.sh            # streams command output and saves it to logs/
├── Makefile
├── gnowork.toml                    # Gno workspace root (lets gnopls find local packages)
├── logs/                           # saved test logs (git-ignored)
└── tmp/                            # local toolchain (git-ignored, created by `make init`)
```

The DCA realm imports GnoSwap realms (`pool`, `router`, `access`, `halt`, `common`,
...). Those are not vendored: `make init` checks out a pinned GnoSwap commit into
`tmp/gnoswap`, and `make setup` symlinks its modules together with this
repository's packages into `tmp/gno/examples/gno.land`, where the gno toolchain
resolves `gno.land/...` imports.

## Getting started

### Prerequisites

- Go (the gno checkout pins its toolchain in `go.mod`; Go downloads it automatically)
- Python 3.8+
- git, make

### Setup

```sh
make init     # pinned gno + GnoSwap checkouts, gno CLI build, then `make setup`
make test     # unit + scenario tests
```

| Target           | What it does                                                                                                                                                                                                                                                                                                                               |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `make init`      | Checks out `GNO_VERSION` and `GNOSWAP_VERSION`, builds `tmp/bin/gno` from that gno commit, then runs `make setup`. Already matching versions are not fetched or rebuilt again (`FORCE=1` forces it).                                                                                                                                       |
| `make setup`     | Resets `tmp/gno` and `tmp/gnoswap` to their pinned commits (`git reset --hard` + `git clean -fdx`), then relinks GnoSwap modules, local packages, and txtar tests. Links from earlier runs, moved or deleted packages, and files generated by gno tools are all removed, so nothing stale is left behind. Every test target runs it first. |
| `make setup-ide` | `make setup`, then configures the editor (see below).                                                                                                                                                                                                                                                                                      |

The toolchain is pinned in the `Makefile`:

| Variable                           | Default                                                |
| ---------------------------------- | ------------------------------------------------------ |
| `GNO_REPO` / `GNO_VERSION`         | `https://github.com/gnoswap-labs/gno.git` / `master`   |
| `GNOSWAP_REPO` / `GNOSWAP_VERSION` | `https://github.com/gnoswap-labs/gnoswap.git` / `main` |
| `GNO_DIR` / `GNOSWAP_DIR` / `GNO`  | `tmp/gno` / `tmp/gnoswap` / `tmp/bin/gno`              |

A version may be a commit SHA, tag, or branch. A branch is resolved once and
then kept: `make init` does not pull newer commits of the same branch unless
`FORCE=1` is given, and a commit SHA gives fully reproducible builds. The
resolved commit is shown by `make init` and stored in
`tmp/.bootstrap/<repo>.version`. To try another version, override it on the
command line (or update the pin in the `Makefile` to make it permanent):

```sh
make init GNOSWAP_VERSION=main
make init GNO_VERSION=<commit-sha>
make init FORCE=1               # re-resolve branches to their latest commit
```

Run `make help` for the full target list.

Work trees in `tmp/` have no `.git`: their git data lives in
`tmp/.bootstrap/<repo>.git` (and the resolved commit in
`tmp/.bootstrap/<repo>.version`). Editors therefore do not report linked files as
changes in nested repositories, while `make setup` can still restore the exact
pinned state.

### Editor setup (VS Code / Cursor)

With the [Gno extension](https://marketplace.visualstudio.com/items?itemName=harry-hov.gno)
and `gnopls`:

```sh
make setup-ide   # then reload the window or run "Gno: Restart Language Server"
```

`gnopls` resolves `gno.land/...` imports from `$GNOROOT/examples`. Without a
GNOROOT containing GnoSwap it cannot find imports such as
`gno.land/p/gnoswap/utils/v1` and reports `undefined: utils` or `undefined: access`.
`make setup-ide`:

1. builds `tmp/ide/gnoroot`, an IDE-only GNOROOT that mirrors `tmp/gno`
   (stdlibs and examples with the linked GnoSwap dependencies) **without** this
   repository's packages. Otherwise gnopls sees each local package twice and
   reports `No packages found for open file`.
2. writes its absolute path to `gno.gnoroot` in `.vscode/settings.json`
   (git-ignored, machine-specific). The extension ignores this setting when
   `GNOROOT` is set in the editor's environment.

Local packages are found through the root `gnowork.toml`; `tmp/` gets its own
`gnowork.toml` so the toolchain checkouts are not scanned. `make setup` refreshes `tmp/ide/gnoroot` automatically
once it exists; re-run `make setup-ide` if the editor settings are lost.

Known gnopls limitations, not fixable in this repository:

- `func init must have no arguments` on `func init(cur realm)`: gnopls
  type-checks with Go's `go/types`, which does not know Gno's realm `init`.
- `No packages found for open file` on `*_filetest.gno`: filetests are
  standalone `main` programs, not package files.

## Testing

Every test target runs `make setup` first, so edits are picked up without extra steps.

| Command                                                                         | Scope                                                        |
| ------------------------------------------------------------------------------- | ------------------------------------------------------------ |
| `make test-unit`                                                                | `*_test.gno` of the p, proxy, and implementation packages    |
| `make test-pkg PKG=gno.land/r/gnoswap/dca_order/impl/v0 RUN=TestSetOrderLimits` | one package, optional test filter                            |
| `make test-scenario`                                                            | filetests in `tests/scenario/dca_order` (`RUN=<file regex>`) |
| `make update-scenario`                                                          | rewrite filetest golden output (review the diff)             |
| `make test-integration`                                                         | all txtar tests, in parallel                                 |
| `make test-integration TEST=dca_order_lifecycle`                                | one txtar test                                               |
| `make list-integration`                                                         | txtar test names                                             |
| `make test` / `make test-all`                                                   | unit + scenario / everything                                 |
| `make lint`, `make fmt`, `make fmt-check`                                       | static checks and formatting                                 |

### Continuous integration

`.github/workflows/ci.yml` runs on GitHub Actions:

| Event | Jobs |
| --- | --- |
| Pull request (opened or updated), push to a branch other than `main` | format check, unit, scenario, and txtar tests |
| Push to `main` (merge) | format check |

The `toolchain` job resolves the pinned `GNO_VERSION` / `GNOSWAP_VERSION` to
commit SHAs and caches `tmp/gno`, `tmp/gnoswap`, `tmp/.bootstrap`, and the gno
CLI under a key made of both SHAs. Each check job restores that cache (no clone,
no build), runs `make init` + `make setup` at the same commits, and uploads
`logs/` when it fails. The txtar job also caches Go build output keyed by
`tmp/gno/go.sum`.

Makefile targets discover packages from `gnomod.toml` files, so every target
also succeeds on a branch without contracts or tests.

### Test logs

Test targets print their logs to the terminal and save the same output under
`logs/`:

```
logs/<target>-<YYYYmmdd-HHMMSS>.log   # one file per run
logs/<target>-latest.log              # symlink to the most recent run
```

| Target                  | What the log contains                                                                                                        |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `test-unit`, `test-pkg` | `=== RUN` / `--- PASS` per test, gas per test                                                                                |
| `test-scenario`         | each filetest's `println` output (`[SCENARIO]`, `[INFO]`) under a `━━━ <file>` header, then gas and per-realm storage deltas |
| `test-integration`      | every txtar command with its stdout/stderr: gas used, storage delta, emitted events, query results                           |

Options:

| Variable        | Effect                                                                                                         |
| --------------- | -------------------------------------------------------------------------------------------------------------- |
| `VERBOSE=0`     | hide per-test lines and scenario output (default `1`)                                                          |
| `EVENTS=1`      | print events emitted by each unit test (`*_test.gno` only; filetests assert events with an `// Events:` block) |
| `METRICS=1`     | print gas, memory, and CPU metrics                                                                             |
| `NO_LOG=1`      | do not write log files                                                                                         |
| `LOG_DIR=<dir>` | log directory (default `logs/`)                                                                                |

```sh
make test-scenario RUN=halt                      # one scenario with its log
make test-pkg PKG=gno.land/r/gnoswap/dca_order/impl/v0 RUN=TestSetCreationFeeBps EVENTS=1
make test-integration TEST=dca_order_lifecycle   # full node log
make clean-logs
```

### Unit tests

- `contracts/p/gnoswap/dca_order/v0`: domain types, scheduling, fee, accumulator,
  settlement, and key encoding math.
- `contracts/r/gnoswap/dca_order`: the store (including spoofed-realm rejection)
  and the uninitialized-proxy guard.
- `contracts/r/gnoswap/dca_order/impl/v0`: implementation logic over an in-memory mock
  store (`_mock_test.gno`), admin guards, and settlement helpers. Admin-guarded
  methods are called through small crossing helpers so `testing.SetRealm` controls
  the caller exactly as the proxy would.

### Scenario tests

`tests/scenario/dca_order/*_filetest.gno` run the full GnoSwap stack in the GnoVM test
runner: pool creation, liquidity, orders, keeper execution, halts, fees, and
multi-user settlement. Assertions panic on failure and the `// Output:` block pins
the printed scenario.

| File                                     | Covers                                               |
| ---------------------------------------- | ---------------------------------------------------- |
| `dca_basic_lifecycle_filetest.gno`       | create, scheduled execution, partial and final claim |
| `dca_cancel_fee_validation_filetest.gno` | cancel/refund, creation fee, validation errors       |
| `dca_halt_filetest.gno`                  | halt scopes for create/execute vs claim/cancel       |
| `dca_multi_user_filetest.gno`            | multiple orders sharing a group, pro-rata output     |

### Integration tests (txtar)

`tests/integration/testdata/*.txtar` start an in-process gno.land node with the
GnoSwap stack and the DCA packages loaded at genesis, then drive it with real
`gnokey` transactions. Files are linked into
`tmp/gno/gno.land/pkg/integration/testdata` as `dca_order_<name>.txtar`.

`make test-integration` runs every selected txtar in a single `go test`
invocation. The gno testscript harness starts one node per txtar and runs them in
parallel, so the total time is about that of the slowest txtar rather than the
sum. Node block time follows the wall clock, so a txtar that waits for an
execution slot (`exec sleep 61`) takes at least that long. Environment overrides
of `misc/integration/run.sh`:

| Variable     | Effect                                                              |
| ------------ | ------------------------------------------------------------------- |
| `PARALLEL=N` | run at most N txtars at once (`go test -parallel`, default GOMAXPROCS) |
| `SEQ=1`      | run them one after another (`SEQ_TS`)                               |
| `TIMEOUT=D`  | overall `go test -timeout` shared by all txtars (default `60m`)     |
| `UPDATE=1`   | rewrite expected output in the txtar files (`UPDATE_SCRIPTS`)       |

The runner prints a per-test summary and fails if any selected test fails or
does not run.

In the harness `test1` (`g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5`) is the GnoSwap
admin and the owner of the `foo`/`bar` test tokens. The DCA escrow address is
`g1jqrfrantndhlcul4r82qwfejfz0llr7yg4gr5p`.

To add a test, drop a new `.txtar` file into `tests/integration/testdata` and run
`make test-integration TEST=dca_order_<name>`.

## Deployment

Deploy in dependency order; the GnoSwap stack must already exist on the target chain.

1. `gno.land/p/gnoswap/dca_order/v0`
2. `gno.land/r/gnoswap/dca_order`
3. `gno.land/r/gnoswap/dca_order/impl/v0` (its `init` registers and activates the implementation)

After deployment, confirm with
`GetImplementationPackagePath()` → `gno.land/r/gnoswap/dca_order/impl/v0`, then
optionally configure `SetCreationFeeBps` / `SetOrderLimits` with the admin key.
Defaults: creation fee 0 bps, minimum 1 unit per round, at most 10,000 rounds.

Keepers poll `GetExecutableGroups(cursor, count)` and call `ExecuteGroup` for each
due group.
