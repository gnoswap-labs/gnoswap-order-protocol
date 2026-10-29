# DCA Order Docker E2E

Run from the repository root with Docker running, Git, Python 3, Go and Make available:

```sh
make init
make test-e2e
```

`make init` prepares the pinned toolchain sources under this checkout's `tmp/`.
`make test-e2e` first runs `make init-keeper`, which checks out the DCA keeper
([gnoswap-order-service](https://github.com/gnoswap-labs/gnoswap-order-service))
into `tmp/order-service`. No keeper image is published, so the E2E image builds
the keeper from that source with the keeper's own module pins.

| Source | Pin |
| --- | --- |
| Gno | `07e44776c26187830b7dcbd2454991b5a1960378` |
| GnoSwap | `0a19202f0293cb8470a6d996fbf1b13df29d7227` (`test/allow-protocol-fee`) |
| DCA keeper | `5a674b4ff5a708c5047a0f6afe853e095dbbd279` (`feat/implements-dca-keeper`) |

Test another keeper revision with a branch, tag or commit; the run records the
resolved commit in `result.json`:

```sh
make test-e2e KEEPER_VERSION=feat/implements-dca-keeper
```

The GnoSwap pin is the `test/allow-protocol-fee` test dependency. It lets the
DCA realm forward execution fees to ProtocolFee; it is not proof that a
production ProtocolFee deployment accepts them.

The image builds Linux tools from these sources. It never reuses host binaries
or mounts the user's keybase. Runtime networking is disabled except container
loopback; no RPC port is published.

## What runs

Each live scenario starts its own gnodev chain with the order realms, creates a
funded BAR/FOO pool and an empty BAZ/FOO pool, deploys a read-only query realm
(`realm/`), and grants the DCA keeper role to a fresh keeper key. The
scenarios run concurrently, so the suite takes as long as its longest one
(about three and a half minutes). The `order_dca_*` actual-node txtar
fixtures run alongside it.

DCA orders use the one-minute interval. `keeper-lifecycle` also allows a
two-minute interval split into one-minute slots, to cover a non-zero slot
offset and groups of different intervals under one keeper.

The keeper runs as one process with its in-memory job queue (scheduler →
queue → executor). It draws each round's time as slot + 6s ± [-4s, +5s]: the
local overlay's window, short enough for one-minute rounds. Every scenario
with a polling keeper checks that each drawn time falls in that window and
that the round's block time is not before it, allowing a block of lag.

| Scenario | Keeper | Assertions |
| --- | --- | --- |
| `keeper-lifecycle` | polling | Two directions of one pair share a slot; each round runs at its own randomized time in a transaction of its own. After round 1 an owner cancels (exact refund of unsold rounds), another order joins the group mid-way, and an owner claims directly. The keeper claims after every third round and after any round that ends orders, so every order is paid and deleted without owner claims. The two-minute group runs only on its odd-minute slot. |
| `halt` | polling | A DCA `execute` halt rejects new orders but not claims; the keeper sends nothing through a due slot and its whole execution window. A `withdraw` halt on `all` rejects claims, cancels, `ClaimGroupOrders` and an authorized direct round, while a new order is still accepted. Halting only `limit` leaves DCA running: the keeper runs the missed round late and the order created during the halt executes. |
| `keeper-guards` | `-once` scans | A keeper key without the role fails preflight. A direct round without the role, below the minimum output, or on an unfilled pool reverts with no custody change. Without quotes the unfillable round fails alone while the healthy rounds execute; with quotes the keeper sends nothing for it, then runs it with a 3% quoted minimum once liquidity appears. A keeper scan racing a second keeper runs a round exactly once. |

Every scenario replays its rounds and payouts from committed receipts,
including the keeper's transactions, with the contract's arithmetic:

- consecutive rounds on slot-aligned schedules, and the next slot after the minimum execution gap;
- the execution fee taken from the swap output and forwarded in full to ProtocolFee;
- the X128 accumulator growing by the net output per unit of input;
- each payout as `floor(amountPerExecution * (accumulator - debt) / 2^128)`.

Owner balances must then change by exactly the replayed payouts and refunds,
the DCA realm by exactly the unpaid remainder (rounding dust only), with no
router or ProtocolFee allowance and no pending fee left behind. Closed orders
must leave the order, owner and group indexes.

Select scenarios or one fixture:

```sh
make test-e2e SCENARIO=halt
make test-e2e SCENARIO=keeper-guards,halt TEST=order_dca_lifecycle
```

Run the suite on the host against a locally built keeper:

```sh
make init init-keeper
(cd tmp/gno/contribs/gnodev && go build -o ../../../bin/gnodev .)
(cd tmp/order-service && go build -o ../bin/dca-keeper ./apps/dca-keeper/cmd/dca-keeper)
(cd tests/e2e/dca_order && go run . suite -scenario all)
```

## Results

Every invocation prints a unique directory under `logs/e2e/`:

- `docker-build.log`: source build output.
- `setup.log`: container-only dependency reset and package linking.
- `suite.log`: live suite output; `suite-state/suite.json`: per-scenario verdicts and reports.
- `suite-state/<scenario>/report.json`: replayed rounds, order outcomes and balance snapshots.
- `suite-state/<scenario>/transactions.json`: every receipt (setup, owners, admin, keeper) with height, success, log and events.
- `suite-state/<scenario>/keeper*.log`: the keeper's JSON logs; `node.log`: the chain.
- `integration.log`: actual-node fixture output and final pass/fail count.
- `result.json`: source pins, the keeper commit, exit codes and durations.

Keys and keeper mnemonics are random per run and stay in the disposable
container. Do not use these development identities on public networks.

This validates the contracts with the real keeper binary on a local chain. It
does not validate production RPC, key management, multiple keeper replicas
beyond the race covered here, or deployment authorization.

