# Limit Orders

GnoSwap limit orders escrow input tokens for a specified pool and exchange ratio. Anyone may execute a partial or full fill when the ratio is available after fees. `ExecuteOrder` is permissionless and the limit-order realm does not apply limit-specific keeper authorization or halt hooks.

For repository-wide toolchain setup and test-runner options, see [Getting started](../README.md#getting-started) and [Testing](../README.md#testing).

## Packages

| Package | Module path | Responsibility |
| --- | --- | --- |
| Pure package | `gno.land/p/gnoswap/order/limit/v0` | `Order`, `Config`, proxy/implementation interfaces, key encoding, and widened arithmetic. |
| Proxy realm | `gno.land/r/gnoswap/order/limit` | Permanent entry point; owns the KV store, escrow address, and upgrade switch. |
| Implementation | `gno.land/r/gnoswap/order/limit/impl/v0` | Order operations, validation, configuration, queries, and events. |

The proxy owns the store and escrow address. Implementations share the versioned pure interfaces and proxy-owned B+trees. Future implementation versions can use the store's `ext:`-namespaced extension accessors; typed proxy accessors are fixed when deployed. `UpgradeImpl` requires admin or governance and refuses to switch while an order operation holds the execution lock.

## Lifecycle and execution

1. Approve the proxy's `Address()` to spend `tokenIn`, then call `CreateOrder`. It escrows `amountIn` and snapshots the execution fee and current DevOps recipient.
2. Anyone may call `ExecuteOrder` with a positive input no greater than the order's remaining balance. The fill consumes exactly that input on the stored pool; it cannot substitute another pool or a multi-hop route.
3. A successful fill pays the owner and fee recipient immediately. Remaining input stays in escrow; the final fill marks the order `EXECUTED`.
4. The owner may call `CancelOrder` to refund unsold input. After the deadline, cancellation refunds the same way but marks the order `EXPIRED`.
5. Anyone may page through `CleanupExpiredOrders` to expire and refund orders. Reaching the deadline blocks execution, but does **not** schedule a refund transaction. No automatic cleanup service is included.

Terminal orders remain in state and owner listings with status `EXECUTED`, `CANCELLED`, or `EXPIRED`. Refunds are recorded separately from traded input. There is no separate claim or withdrawal step.

Tokens must be registered GRC20 keys, such as `gno.land/r/onbloc/foo.FOO`, not bare realm paths or addresses. `poolPath` is the canonical GnoSwap pool ID for the pair and fee tier. Native coins are not accepted; use registered wrapped tokens where appropriate.

## Price and fees

`minAmountOut` is the original owner-net output target for the whole order, before applying `slippageBps`. For a fill of `fillInput`, the owner must receive at least:

```text
ceil(minAmountOut * fillInput * (10000 - slippageBps) / (amountIn * 10000))
```

Slippage can permit execution below the original target ratio; use zero slippage for a strict ratio. Orders use the token pair's exchange ratio, not a USD-price trigger.

The default order execution fee is **50 bps (0.5%)**, paid in the output token to the snapshotted DevOps recipient, not to the caller. Each fill charges the increase of `floor(cumulative Router-net output * feeBps / 10000)`, so splitting fills cannot evade fee rounding. Pool and Router fees are separate. The Router uses its current fee at execution; the order's fee rate and recipient stay fixed from creation.

`routerNetOutput` and cumulative `grossOutput` are net of Router fees but before the order execution fee. The owner-net minimum is checked after both fees. Amounts and cumulative output must fit `int64`; arithmetic intermediates use `uint256` and are checked against the read-only `maxInt64U256` bound.

Execution verifies actual token balance deltas, clears Router allowance, and updates accounting before owner and recipient payments while holding the lock.

## Configuration

Admin or governance can update these parameters:

| Setter | Default | Allowed values / effect |
| --- | --- | --- |
| `SetExecutionFeeBps` | 50 bps | 0–50; snapshotted into new orders only. |
| `SetOrderDeadlines` | 300–2,592,000 seconds | `minDuration >= 300`, `maxDuration <= 2,592,000`, and `minDuration <= maxDuration`; applies to new orders. |
| `SetMaxCleanupBatch` | 100 records | 1–500; caps records examined by later cleanup calls. |

Slippage is bounded to 0–1,000 bps. Read-only ID queries cap each page at 100. Reactivating the same implementation preserves configuration and existing order state; initialization creates only missing store keys.

## Public API

Call the permanent proxy, not `impl/v0`. Shared implementation and store interfaces are in [`types.gno`](../contracts/p/gnoswap/order/limit/v0/types.gno).

```go
func Address() address
func CreateOrder(cur realm, poolPath, tokenIn, tokenOut string,
    amountIn, minAmountOut, slippageBps, expiredAt int64) uint64
func ExecuteOrder(cur realm, orderID uint64, amountIn int64) (
    actualInput int64, routerNetOutput int64)
func CancelOrder(cur realm, orderID uint64) (refundIn int64)
func CleanupExpiredOrders(cur realm, startAfterOrderID uint64,
    maxOrders int) (expired int, nextCursor uint64)

func SetExecutionFeeBps(cur realm, feeBps int64)
func SetOrderDeadlines(cur realm, minDuration, maxDuration int64)
func SetMaxCleanupBatch(cur realm, maxOrders int64)
func UpgradeImpl(cur realm, packagePath string)
func GetImplementationPackagePath() string

func GetOrderJSON(orderID uint64) string
func GetConfigJSON() string
func GetOrderIDs(startAfterID uint64, count int) string
func GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string
func GetExecutionQuote(orderID uint64, amountIn int64) string
```

`expiredAt` is a Unix timestamp in seconds. IDs are `uint64`; token amounts, fee rates, and timestamps are `int64`. Execution requires an explicit positive amount; only `GetExecutionQuote` treats zero as the remaining input.

### Queries and pagination

- `GetOrderJSON` returns `""` for an unknown ID. Otherwise it includes the stored terms, fee snapshot, status, `filledInput`, `refundedInput`, `remainingInput`, `grossOutput`, `executionFee`, and cumulative `userOutput`. `active` checks status, deadline, and remaining input; `expired` means the deadline has passed, whether or not cleanup has run.
- JSON numbers, including IDs and timestamps, are strings to preserve 64-bit precision in clients; boolean flags are JSON booleans.
- ID getters return comma-separated IDs strictly greater than `startAfterID`, in numeric order, including terminal history. Start at 0, then pass the last returned ID. Nonpositive counts return `""`; counts above 100 are clamped.
- Cleanup examines at most `min(maxOrders, maxCleanupBatch)` records, including terminal and unexpired orders. It returns a nonzero `nextCursor` while more records remain, and 0 when exhausted. Continue when the cursor is nonzero even if `expired` is zero.
- `GetExecutionQuote` returns `""` for an unknown order. It reports the fixed `poolPath`, requested `amountIn`, `routerNetOutput`, incremental `executionFee`, `userOutput`, `minimumUserOutput`, `executable`, and `error`. It does not execute or reserve liquidity. `executable` is an economic assessment, not a transaction guarantee: execution rechecks state, balances, and downstream restrictions.

### Events and errors

Order events are `LimitOrderCreated`, `LimitOrderFilled`, `LimitOrderCompleted`, `LimitOrderCancelled`, and `LimitOrderExpired`. All include immediate-caller context (`prevAddr`, `prevRealm`); the order owner is a separate field. Fill events distinguish Router-net output, owner output, and incremental fee. Terminal events include final accounting. Configuration changes emit `LimitOrderConfigUpdated` with `key`, `prevValue`, and `newValue`.

Limit-order errors use stable `[GNOSWAP-ORDER-LIMIT-NNN]` codes. Expected internal failures return errors; entry points panic with their string messages. Dependency errors, including access-control errors, may retain their original format. See the [domain](../contracts/p/gnoswap/order/limit/v0/errors.gno), [implementation](../contracts/r/gnoswap/order/limit/impl/v0/errors.gno), and [proxy](../contracts/r/gnoswap/order/limit/errors.gno) error definitions.

## Project layout

```text
contracts/p/gnoswap/order/limit/v0/       # domain types, interfaces, helpers, unit tests
contracts/r/gnoswap/order/limit/           # permanent proxy, store, upgrade guard, unit tests
contracts/r/gnoswap/order/limit/impl/v0/   # implementation and unit tests
tests/scenario/limit/                     # six standalone limit_*_filetest.gno scenarios
tests/integration/testdata/limit_lifecycle.txtar
```

## Tests

The pure-domain tests cover proportional rounding, cumulative fee boundaries, overflow, expiry, refund-once behavior, and numeric/owner key ordering. Proxy tests cover store write authorization, extension isolation, and upgrade guards.

The six filetests in `tests/scenario/limit/` cover lifecycle and balances, factory-token registry keys, fee snapshots and configuration authorization, same-version upgrades, bounded expiry cleanup, historical pagination, and slippage in both directions. Assertions panic on failure.

The node lifecycle fixture at `tests/integration/testdata/limit_lifecycle.txtar` submits real local transactions and checks typed results, events, partial-fill payout, owner-only cancellation and refunds, fee snapshots across configuration changes and upgrades, paged history, and failed-swap rollback. Run it with:

```sh
make test-integration TEST=order_limit_lifecycle
```

## Deployment

No external-chain deployment workflow is included. With compatible GnoSwap dependencies available, publish the pure package, permanent proxy, and `impl/v0` in that order. The implementation's `init` registers it with the proxy. Verify `GetImplementationPackagePath()` and `GetConfigJSON()`, registered tokens and pools, and the DevOps fee recipient before accepting deposits. Users must approve the proxy address, not an implementation address.
