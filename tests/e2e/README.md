# Limit Order Docker E2E

Run from the repository root with Docker running, Git, Python 3, Go and Make available:

```sh
make init
make test-e2e
```

`make init` prepares independent toolchain sources under this checkout's `tmp/`.
The Makefile pins Gno to `07e44776c26187830b7dcbd2454991b5a1960378` and
GnoSwap to `0a19202f0293cb8470a6d996fbf1b13df29d7227`.
The latter is the existing `test/allow-protocol-fee` test dependency, not proof
that a production ProtocolFee deployment accepts Limit deposits.
Read-only mainnet inspection found the active ProtocolFee `/v1` implementation
still restricts `AddToProtocolFee` to pool, position, router and staker roles.
The prospective Limit proxy address is not one of those callers. A compatible
ProtocolFee authorization change is a deployment prerequisite; do not reassign
an unrelated protocol role to bypass that restriction.
Do not point setup at another development worktree: setup resets and cleans
its bootstrap dependency checkouts before linking packages.

The image builds Linux tools from these sources. It never reuses host binaries
or mounts the user's keybase. Runtime networking is disabled except container
loopback; no RPC port is published. Each live scenario starts a fresh Gno node,
loads real contracts and tokens, creates a pool and liquidity, deploys the E2E
query/consumer realm, and executes signed transactions with isolated test keys.
The consumer realm is a test adapter authorized by the shared Keeper policy;
it is not a production Keeper gateway or an access-control recommendation.

## Scenarios

The Go suite runs these cases:

| Scenario | Assertions |
| --- | --- |
| `conditional-book` | A live polling Keeper leaves an unmarketable order pending, then fills after a real market swap changes its quote. |
| `full-fill` | Escrow deposit, complete fill, immediate owner output and fee events, terminal order removal. |
| `multi-fill` | Repeated partial fills, cumulative fee rounding, exact owner payouts and completion. |
| `partial-cancel` | Two partial fills followed by owner cancellation and exact remaining-input refund. |
| `expired-refund` | Two partial fills, actual wall-clock expiry, expired refund event and exact remaining-input refund. |
| `minimum-net` | A committed failed execution leaves order and token balances unchanged; cancellation still refunds. |
| `unauthorized` | Unauthorized execution fails without changing order or balances; an authorized retry settles. |
| `keeper-races` | Real transactions cancel, partially fill, fully fill or move the price after a Keeper quote; the stale attempt rolls back and the same pass processes a healthy peer. Unexpected authorization failures remain fatal. |
| `shared-custody` | Two owners and opposite token directions share custody with deferred fees; mixed Keeper fills, one owner's refund and resumed fee forwarding preserve exact per-owner/per-token accounting. |

Expiry deliberately waits for the contract's minimum duration rather than
shortening the production policy or injecting expired storage. Allow at least
six minutes for the complete suite after building the image.

The container also runs the repository's `order_limit_*` actual-node txtar
fixtures, including real token-pull balance/allowance failures, Router/minimum
rollback, cancellation rollback, fee snapshots, pending fees, Keeper/halt
boundaries and implementation upgrades. These execute real node transactions;
filetest `revive` is not used as evidence of transaction rollback.

`limit_native_refund_transfer_failure` first commits a partial fill, then uses
the real token issuer's `Burn` to leave escrow one unit short. The canonical
token rejects the refund transfer; order state, both indexes, balances and
allowances must match the post-burn snapshot. Restoring that unit with real
`Mint` permits exactly one remainder refund. This is a real transfer rejection,
not a panic inserted after a successful transfer.

An independent owner-payout rejection is not fabricated: with the pinned
canonical tokens, a valid distinct owner and a supply-consistent ledger,
Router credits the gross output before Limit transfers the smaller net
amount. Those tokens have no recipient rejection hook. Existing settlement
abort fixtures separately cover transaction rollback after successful payout.
Tokens with additional transfer restrictions require their own integration
validation.

Select a live scenario or an integration fixture:

```sh
make test-e2e SCENARIO=minimum-net
make test-e2e SCENARIO=full-fill TEST=order_limit_native_wallet_creation
```

`SCENARIO` narrows only the live suite. `TEST` narrows only the txtar fixtures;
without it, all Limit fixtures run. An unknown fixture fails the command.

## Results

Every invocation prints a unique directory under `logs/e2e/`:

- `docker-build.log`: source build output.
- `setup.log`: container-only dependency reset and package linking.
- `suite.log`: live suite output.
- `suite-state/suite.json`: per-case verdicts and reports.
- `suite-state/run-001/<scenario>/report.json` and `transactions.json`: chain state,
  token balances, transaction hashes, heights, success flags and emitted events.
- Per-case `node.log`, and live Keeper logs for `conditional-book`.
- `integration.log`: actual-node fixture output and final pass/fail count.
- `result.json`: dependency pins and live-suite/integration exit codes.

Any suite or integration failure returns a nonzero exit code. Inspect individual
case errors in `suite.json` and their node logs. Private random account keys stay
inside the disposable container; the artifact export excludes key directories.
The upstream integration output may contain Gno's publicly known development
genesis seed. Do not use development identities or this fixture environment on
public networks.

This is Contract E2E plus a local Keeper execution harness. It does not validate
external Keeper service deployment, production RPC/indexer integration,
performance, availability or production signing/key management.
