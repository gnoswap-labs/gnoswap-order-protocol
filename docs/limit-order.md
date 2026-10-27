# Limit Orders

GnoSwap limit orders escrow input for a token pair and owner-net minimum. Each fill receives backend-supplied `routeArr` and `quoteArr` strings in GnoSwap Router format. The Limit API has no quote endpoint; a backend can simulate directly through the Router. The order does not store a route or choose, optimize, or fall back to another route. The shared keeper policy restricts `ExecuteOrder` to `LIMIT_ORDER_KEEPER` by default, with no admin bypass.

For repository-wide toolchain setup and test-runner options, see [Getting started](../README.md#getting-started) and [Testing](../README.md#testing).

## Packages

| Package | Module path | Responsibility |
| --- | --- | --- |
| Pure package | `gno.land/p/gnoswap/order/limit/v0` | `Order`, `Config`, proxy/implementation interfaces, key encoding, and widened arithmetic. |
| Proxy realm | `gno.land/r/gnoswap/order/limit` | Permanent entry point; owns the KV store, escrow address, and upgrade switch. |
| Implementation | `gno.land/r/gnoswap/order/limit/impl/v0` | Order operations, validation, configuration, queries, and events. |

The proxy owns the store and escrow address. Implementations share the versioned pure interfaces and proxy-owned B+trees. Future implementation versions can use the store's `ext:`-namespaced extension accessors; typed proxy accessors are fixed when deployed. `UpgradeImpl` requires admin or governance.

## Lifecycle and execution

1. Approve the proxy's `Address()` to spend `tokenIn`, then call `CreateOrder`. It escrows `amountIn` and snapshots the execution fee rate; Limit has no fee-recipient setting.
2. A caller authorized by the shared keeper policy supplies a positive input no greater than the order's remaining balance, plus `routeArr` and `quoteArr`, for every partial or full fill. Both strings are supplied anew; no route is pinned at creation.
3. A successful fill pays the owner immediately and accounts for its incremental execution fee. Limit attempts to forward fees through ProtocolFee; if forwarding is deferred, the owner payout is unchanged. Remaining input stays in escrow; the final fill marks the order `EXECUTED`.
4. The owner may call `CancelOrder` to refund unsold input. After the deadline, cancellation refunds the same way but marks the order `EXPIRED`.
5. Anyone may page through `CleanupExpiredOrders` to expire and refund orders. Reaching the deadline blocks execution, but does **not** schedule a refund transaction. No automatic cleanup service is included.

Terminal orders remain in state and owner listings with status `EXECUTED`, `CANCELLED`, or `EXPIRED`. Refunds are recorded separately from traded input. There is no separate claim or withdrawal step.

Pending protocol fees are tracked separately from order escrow by output-token path, belong to protocol fee accounting rather than the owner, and are never included in cancellation or expiry refunds.

Tokens must be distinct, registered GRC20 keys, such as `gno.land/r/onbloc/foo.FOO`, not bare realm paths or addresses. Creation does not require an existing direct pool or select/store a route, so orders may be created for pairs that are only connected through multi-hop routes. Native coins are not accepted; use registered wrapped tokens where appropriate.

## Keeper authorization

`gno.land/r/gnoswap/order/keeper` maps the permanent limit proxy target and `ExecuteOrder` selector to `LIMIT_ORDER_KEEPER` (role 2) by default. No accounts receive that role automatically; admin and governance have no implicit execution bypass. Admin or governance must grant it to execution callers before fills can run.

Authorization uses the immediate caller, not the transaction origin or implementation package path. A consumer realm must itself hold the configured role, even when its caller is a keeper. The administrator may select a custom role or `PublicRole`; a closed target denies execution regardless of role. Unauthorized fills fail with `GNOSWAP-ORDER-LIMIT-026`.

Owner cancellation and public expiry cleanup do not require a keeper role. Check `keeper.IsAuthorized` when preparing a fill transaction; an external Router quote does not establish execution authorization.

## Halt policy

`gno.land/r/gnoswap/order/halt` controls two independent operations for the `limit` target. A switch is effective when either `limit` or `all` is halted; DCA-specific switches do not affect limit orders.

| Halted operation | Blocked entry points | Still available |
| --- | --- | --- |
| `execute` | `ExecuteOrder` | Creation, owner cancellation, public expiry cleanup, queries, administration |
| `withdraw` | `CreateOrder`, `ExecuteOrder`, `CancelOrder`, `CleanupExpiredOrders` | Queries, configuration, implementation upgrades |

A withdrawal halt also blocks deposits and sales: funds must not enter escrow or be sold while owners cannot recover them. Expired orders remain pending until refunds resume; lifting a halt does not itself send a refund. Reads do not change stored status. Administration remains subject to its normal authorization checks.

Halted operations fail with `GNOSWAP-ORDER-LIMIT-027` and the blocking operation. Typed getters remain available; they do not execute swaps or check keeper identity.

## Price and fees

The backend supplies `routeArr` and `quoteArr` anew for every fill. For an off-chain preview it may call Router `DrySwapRoute` directly with the order-derived minimum; this read-only simulation applies the Router's route, allocation, pool, liquidity, and minimum-output checks. It is not part of the Limit API or a fill preflight.

Each route is a sequence of pool paths in `tokenIn:tokenOut:fee` format, where `fee` is the decimal fee tier; `*POOL*` joins hops within one route, and commas separate routes. Each route must start with the order's input token and end with its output token, and adjacent hops must connect.

The Router supports 1–7 routes with 1–3 hops per route. `quoteArr` contains one positive integer percentage per route; each value is at most 100 and the values sum to 100. Use `quoteArr="100"` for a single route. The Router allocates each non-final route by its percentage of the total input; the final route receives all remaining input, including integer-division remainder.

The limit implementation copies Router's `validateRoutePaths` path validator unchanged. Live fills call Router `ExactInSwapRoute` directly with the supplied `routeArr`, `quoteArr`, and order-derived minimum output; the Router validates and executes that plan during the swap. Route and pool errors propagate with their original Router messages/codes.

For example, this illustrative plan splits input 60/40 between a direct pool and a two-hop path. The pools named by the paths must exist and connect as encoded:

```go
routeArr := "gno.land/r/gnoswap/gns.GNS:gno.land/r/gnoland/wugnot.wugnot:500," +
    "gno.land/r/gnoswap/gns.GNS:gno.land/r/onbloc/foo.FOO:3000*POOL*" +
    "gno.land/r/onbloc/foo.FOO:gno.land/r/gnoland/wugnot.wugnot:500"
quoteArr := "60,40"
```

`minAmountOut` is the original owner-net output target for the whole order, before applying `slippageBps`. For a fill of `fillInput`, the owner must receive at least:

```text
ceil(minAmountOut * fillInput * (10000 - slippageBps) / (amountIn * 10000))
```

Slippage can permit execution below the original target ratio; use zero slippage for a strict ratio. Orders use the token pair's exchange ratio, not a USD-price trigger.

The default order execution fee is **50 bps (0.5%)**. The `feeBps` rate is snapshotted at order creation; each fill charges the increase in `floor(cumulative Router-net output * feeBps / 10000)`, so splitting fills cannot evade fee rounding. The incremental fee is charged from output and excluded from the owner's payout whether it is deposited immediately or deferred. Pool and Router fees are separate; the Router uses its current fee at execution.

For a forwarding attempt, Limit approves the ProtocolFee realm for exactly the amount to be submitted and calls `pf.AddToProtocolFee(cross(cur), outputToken, fee)`. The ProtocolFee API pulls those tokens from Limit custody and registers its distribution buckets. Limit clears the ProtocolFee allowance after the attempt.

If the global ProtocolFee operation is halted or `AddToProtocolFee` returns an error, the fill still succeeds and the owner receives the same net payout. The charged fee remains in Limit custody as a pending amount keyed to its output-token path. `GetPendingProtocolFeeAmount(tokenPath string)` returns that amount, or zero when none is pending. On a later fill with the same output token, Limit tries to forward the pending amount plus that fill's incremental fee; this collection runs even when the current incremental fee is zero. Pending amounts for different tokens are never combined. If forwarding is still halted or returns an error, the amount remains pending. There is no separate flush endpoint or background retry service.

The execution-fee fields in Limit fill/completion events report fees charged, not necessarily fees deposited at that moment. A ProtocolFee `AddToProtocolFee` event confirms a successful deposit.

`routerNetOutput` and cumulative `grossOutput` are net of Router fees but before the order execution fee. The owner-net minimum is checked after both fees. Amounts and cumulative output must fit `int64`; arithmetic intermediates use `uint256` and are checked against the read-only `maxInt64U256` bound.

Execution requires the Router to consume the full requested input. It verifies actual token balance deltas and clears Router allowance; Limit separately clears its ProtocolFee allowance after a forwarding attempt.

## Configuration

Admin or governance can update these parameters:

| Setter | Default | Allowed values / effect |
| --- | --- | --- |
| `SetExecutionFeeBps` | 50 bps | 0–50; snapshotted into new orders only. |
| `SetOrderDeadlines` | 300–2,592,000 seconds | `minDuration >= 300`, `maxDuration <= 2,592,000`, and `minDuration <= maxDuration`; applies to new orders. |
| `SetMaxCleanupBatch` | 100 records | 1–500; caps records examined by later cleanup calls. |

Slippage is bounded to 0–1,000 bps. Read-only trees let callers choose their own iteration bounds and page size. Reactivating the same implementation preserves configuration and existing order state; initialization creates only missing store keys.

Limit does not configure a fee destination: GnoSwap ProtocolFee controls how successfully deposited fees are distributed. The global ProtocolFee halt is separate from the Limit order halt; a halted ProtocolFee operation defers forwarding without halting a Limit fill.

## Public API

Call the permanent proxy, not `impl/v0`. Shared implementation and store interfaces are in [`types.gno`](../contracts/p/gnoswap/order/limit/v0/types.gno).

```go
func Address() address
func CreateOrder(cur realm, tokenIn, tokenOut string,
    amountIn, minAmountOut, slippageBps, expiredAt int64) uint64
func ExecuteOrder(cur realm, orderID uint64, amountIn int64,
    routeArr, quoteArr string) (actualInput int64, routerNetOutput int64)
func CancelOrder(cur realm, orderID uint64) (refundIn int64)
func CleanupExpiredOrders(cur realm, startAfterOrderID uint64,
    maxOrders int) (expired int, nextCursor uint64)

func SetExecutionFeeBps(cur realm, feeBps int64)
func SetOrderDeadlines(cur realm, minDuration, maxDuration int64)
func SetMaxCleanupBatch(cur realm, maxOrders int64)
func UpgradeImpl(cur realm, packagePath string)
func GetImplementationPackagePath() string

func GetOrder(orderID uint64) *plimit.Order
func GetConfig() *plimit.Config
func GetPendingProtocolFeeAmount(tokenPath string) int64
func GetOrders() *rotree.ReadOnlyTree
func GetOrdersByOwner() *rotree.ReadOnlyTree
```

`expiredAt` is a Unix timestamp in seconds. IDs are `uint64`; token amounts, fee rates, and timestamps are `int64`. Execution requires an explicit positive amount:

```go
actualInput, routerNetOutput := ExecuteOrder(cur, orderID, amountIn, routeArr, quoteArr)
```

This is a breaking proxy ABI change: callers must pass both strings to every fill; the legacy `routePath` overload is removed. Routing plans are not stored and must be supplied again for each fill.

### Queries and pagination

- `GetOrder` returns `nil` for an unknown ID, otherwise a detached copy of the stored [`Order`](../contracts/p/gnoswap/order/limit/v0/order.gno), including terminal history. Its methods expose order terms, fee-rate snapshot, status, and cumulative accounting. Use `GetMinimumOutput(amountIn)` for the per-fill minimum, `IsActive(now)` / `IsExpired(now)` for time-dependent state, and `GrossOutput() - ExecutionFee()` for cumulative owner output. Orders do not store routing plans or a ProtocolFee destination.
- `GetConfig` returns a detached copy of the current [`Config`](../contracts/p/gnoswap/order/limit/v0/config.gno), including the execution fee rate, deadlines, and cleanup limit. It has no fee-recipient setting. Mutating a returned order or configuration cannot modify stored state.
- `GetPendingProtocolFeeAmount(tokenPath)` returns the protocol fee amount pending for that output-token path, or zero if no amount is pending. Pending fees are not order-owner funds and are not included in cancel or expiry refunds.
- `GetOrders` returns a live `rotree.ReadOnlyTree` view keyed by `plimit.OrderKey(id)`, with detached `*plimit.Order` values. Reads and iteration clone entries lazily; no full-tree copy is made. Tree mutation is rejected.
- `GetOrdersByOwner` returns the global read-only index: `plimit.OwnerOrderKey(owner, id)` maps to a `uint64` order ID. Iterate from `plimit.OwnerOrderKey(owner, cursor)` to `plimit.PrefixEnd(plimit.OwnerOrderPrefix(owner))`, skip IDs at or below the cursor, and stop after the caller's chosen page size. Terminal orders remain in both trees. Object and tree getters do not serialize JSON or comma-separated IDs.
- Cleanup examines at most `min(maxOrders, maxCleanupBatch)` records, including terminal and unexpired orders. It returns a nonzero `nextCursor` while more records remain, and 0 when exhausted. Continue when the cursor is nonzero even if `expired` is zero.

### Events and errors

Order events are `LimitOrderCreated`, `LimitOrderFilled`, `LimitOrderCompleted`, `LimitOrderCancelled`, and `LimitOrderExpired`. All include immediate-caller context (`prevAddr`, `prevRealm`); the order owner is a separate field. Creation, completion, and refund events do not imply a fixed route. Fill events include the exact supplied `routeArr` and `quoteArr` strings, distinguish Router-net output, owner output, and incremental execution fee, and report the complete routing plan. Terminal events include final accounting. Configuration changes emit `LimitOrderConfigUpdated` with `key`, `prevValue`, and `newValue`.

`LimitOrderCreated` includes the order's snapshotted `feeBps`. Limit configuration events do not change a fee destination because none is configurable. Fill/completion `executionFee` fields report charged incremental fees even when ProtocolFee forwarding is deferred; a ProtocolFee `AddToProtocolFee` event confirms a successful deposit.

Limit-order errors use stable `[GNOSWAP-ORDER-LIMIT-NNN]` codes for order-specific failures. Route and pool validation errors retain their original Router messages/codes rather than being translated to a Limit route error. Expected internal failures return errors; entry points panic with their string messages. Dependency errors, including access-control errors, may retain their original format. See the [domain](../contracts/p/gnoswap/order/limit/v0/errors.gno), [implementation](../contracts/r/gnoswap/order/limit/impl/v0/errors.gno), and [proxy](../contracts/r/gnoswap/order/limit/errors.gno) error definitions.

## Project layout

```text
contracts/p/gnoswap/order/limit/v0/       # domain types, interfaces, helpers, unit tests
contracts/r/gnoswap/order/limit/           # permanent proxy, store, implementation upgrades, unit tests
contracts/r/gnoswap/order/limit/impl/v0/   # implementation and unit tests
tests/scenario/limit/                     # ten limit_*_filetest.gno scenarios
tests/integration/testdata/limit_lifecycle.txtar
```

## Tests

The pure-domain tests cover proportional rounding, cumulative fee boundaries, overflow, expiry, refund-once behavior, and numeric/owner key ordering. Proxy tests cover store write authorization, extension isolation, and implementation upgrades.

Ten filetests in `tests/scenario/limit/` cover lifecycle and balances, fee snapshots/configuration authorization, upgrades, bounded expiry cleanup, typed getter isolation, owner-index pagination, slippage, supplied single/multi-hop/split routes, keeper policies, independent/global order halts, refund resumption, and DCA/Limit isolation. Fee scenarios cover ProtocolFee settlement and deferral, cancellation-preserved pending fees, and zero-fee fills that drain pending without charging the owner twice.

The node lifecycle fixture at `tests/integration/testdata/limit_lifecycle.txtar` submits real local transactions and checks typed getters, read-only history trees, supplied routing plans, partial-fill payouts, refunds, fee snapshots, ProtocolFee deposits, token-isolated pending balances, upgrade preservation, zero-fee draining, and Router-rejection rollback. A deployed consumer realm proves immediate-caller authorization in both directions. Order execute/withdraw halt transactions check unchanged escrow/accounting on rejection and resumed fills/refunds; ProtocolFee collection halt transactions instead preserve successful fills and defer only fee collection. Live fills enforce the owner-net minimum, full input, custody deltas, and cleared allowances.

```sh
make test-integration TEST=order_limit_lifecycle
```

## ProtocolFee compatibility

Limit forwards execution fees through the ProtocolFee realm's `AddToProtocolFee` API, which pulls tokens from Limit and registers distribution buckets. The dependency pinned for this repository, `test/allow-protocol-fee`, grants the caller permission needed by this integration. The production upstream still restricts callers, so a compatible upstream permission or release is required before real deployment.

## Deployment

With compatible GnoSwap dependencies and the shared keeper and halt realms available, publish the pure package, permanent proxy, and `impl/v0` in that order. The implementation's `init` registers it with the proxy. Grant `LIMIT_ORDER_KEEPER` to execution callers and verify `keeper.IsAuthorized` for the proxy target. Verify `GetImplementationPackagePath()`, `GetConfig()`, effective `limit` halt switches, registered tokens and pools, and that Limit can successfully call ProtocolFee before accepting deposits. Users must approve the proxy address, not an implementation address.
