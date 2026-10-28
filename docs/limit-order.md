# Limit Orders

GnoSwap limit orders escrow a total `makingAmount` of `tokenIn` against a total `takingAmount` owner-net output target. Each fill separately supplies its per-fill `amountIn` and backend-supplied `routeArr` and `quoteArr` strings in GnoSwap Router format. The Limit API has no quote endpoint; a backend can simulate directly through the Router. The order does not store a route or choose, optimize, or fall back to another route.

For repository-wide toolchain setup and test-runner options, see [Getting started](../README.md#getting-started) and [Testing](../README.md#testing).

## Packages

| Package | Module path | Responsibility |
| --- | --- | --- |
| Pure package | `gno.land/p/gnoswap/order/limit/v0` | `Order`, `Config`, proxy/implementation interfaces, key encoding, and widened arithmetic. |
| Proxy realm | `gno.land/r/gnoswap/order/limit` | Permanent entry point; owns the KV store, escrow address, and upgrade switch. |
| Implementation | `gno.land/r/gnoswap/order/limit/impl/v0` | Order operations, validation, configuration, queries, and events. |

The proxy owns the store and escrow address. Implementations share the versioned pure interfaces and proxy-owned B+trees. Future implementation versions can use the store's `ext:`-namespaced extension accessors; typed proxy accessors are fixed when deployed. `UpgradeImpl` requires admin or governance.

## Lifecycle and execution

1. Approve the proxy's `Address()` to spend `makingAmount`, then call `CreateOrder(tokenIn, tokenOut, makingAmount, takingAmount, slippageBps, expiresAt)`. It escrows the total `makingAmount` and snapshots the `executionFeeBps` rate; Limit has no fee-recipient setting.
2. Anyone may execute a partial or full fill by supplying a positive per-fill `amountIn` no greater than the order's remaining input, plus `routeArr` and `quoteArr`. `makingAmount` and `takingAmount` are order-wide targets, not fill amounts. Both route strings are supplied anew; no route is pinned at creation.
3. A successful fill pays the owner immediately and accounts for its incremental execution fee. Limit attempts to forward that fee through ProtocolFee; if forwarding is deferred, the owner payout is unchanged. Remaining input stays in escrow; the final fill marks the order `EXECUTED`.
4. The owner may call `CancelOrder` to refund unsold input. At or after a finite deadline, cancellation still refunds the same way but marks the order `EXPIRED`.
5. Anyone may page through `CleanupExpiredOrders` to expire and refund eligible orders. Reaching a finite deadline blocks execution but does **not** schedule a refund transaction. No automatic cleanup service is included.

`expiresAt` is an absolute Unix timestamp in seconds. A finite expiry must be in the future and its duration from creation must be within the configured `minOrderDuration` and `maxOrderDuration`; those bounds can be set within 300 seconds to 2,592,000 seconds (30 days). `expiresAt = 0` is the no-expiry exception and is not constrained by that finite-duration range; negative values are rejected.

Terminal orders remain in state and owner listings with status `EXECUTED`, `CANCELLED`, or `EXPIRED`. Refunds are recorded separately from traded input. There is no separate claim or withdrawal step.

Pending protocol fees are tracked separately from order escrow by output-token path, belong to protocol fee accounting rather than the owner, and are never included in cancellation or expiry refunds.

Tokens must be distinct, registered GRC20 keys, such as `gno.land/r/onbloc/foo.FOO`, not bare realm paths or addresses. Creation does not require an existing direct pool or select/store a route, so orders may be created for pairs that are only connected through multi-hop routes. Native coins are not accepted; use registered wrapped tokens where appropriate.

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

`makingAmount` and `takingAmount` are the total input escrow and total owner-net output target for the whole order, before slippage. They are not per-fill amounts. For one fill with per-fill `amountIn`, the owner must receive at least:

```text
ceil(takingAmount * amountIn * (10000 - slippageBps) / (makingAmount * 10000))
```

`slippageBps` can permit execution below the original target ratio; use zero slippage for a strict ratio. Orders use the token pair's exchange ratio, not a USD-price trigger.

The default order execution fee is **50 bps (0.5%)**. The `executionFeeBps` rate is snapshotted at order creation; each fill charges the increase in `floor(cumulative Router-net output * executionFeeBps / 10000)`, so splitting fills cannot evade fee rounding. This incremental fee is charged from output and excluded from the owner's payout whether it is deposited immediately or deferred. This is the only Limit execution fee; `LimitProtocolFeeCollected.protocolFeeAmount` reports that same fee and is not an additional charge. Pool and Router fees are separate; the Router uses its current fee at execution.

For a forwarding attempt, Limit approves the ProtocolFee realm for exactly the combined amount to submit (the current fill's execution fee plus any pending amount for that output token), then calls `pf.AddToProtocolFee`. The ProtocolFee API pulls those tokens from Limit custody and registers its distribution buckets. After `AddToProtocolFee` returns, including with an error, Limit resets the ProtocolFee allowance to zero; a panic aborts before that reset.

If ProtocolFee collection is halted or `AddToProtocolFee` returns an error, the fill still succeeds and the owner receives the same net payout. The charged execution fee remains in Limit custody as a pending amount keyed to its output-token path. `GetPendingProtocolFeeAmount(tokenPath string)` returns that amount, or zero when none is pending. On a later fill with the same output token, Limit tries to forward the pending amount plus that fill's incremental execution fee; collection runs even when the current fee is zero, so that fill can flush pending fees. Pending amounts for different tokens are never combined. If forwarding is still halted or returns an error, the amount remains pending. There is no separate flush endpoint or background retry service.

`LimitProtocolFeeCollected` reports settlement for a fill. Its exact keys are `prevAddr`, `prevRealm`, `orderId`, `tokenPath`, `protocolFeeAmount`, `forwardedAmount`, and `pendingAmount`. `protocolFeeAmount` is the incremental execution fee charged by the current fill (the fill event's `executionFee`); `forwardedAmount` is the total actually forwarded in this attempt, including any older pending amount; `pendingAmount` is the token-wide total still pending after the attempt. The event emits when any of those three amounts is positive, including a zero-current-fee fill that forwards or retains a nonzero pending balance, and is omitted when all three are zero.

`LimitOrderFilled.executionFee` is the incremental fee charged by that fill. `cumulativeExecutionFee` on fill and completion events reports fees charged to date, not necessarily fees deposited at that moment. A ProtocolFee `AddToProtocolFee` event confirms a successful deposit.

`routerNetOutput` and cumulative `grossOutput` are net of Router fees but before the order execution fee. The owner-net minimum is checked after both fees. Amounts and cumulative output must fit `int64`; arithmetic intermediates use `uint256` and are checked against the read-only `maxInt64U256` bound.

Execution requires the Router to consume the full requested input. It verifies actual token balance deltas and clears Router allowance; Limit separately clears its ProtocolFee allowance after a forwarding attempt.

## Configuration

Admin or governance can update these parameters:

| Setter | Default | Allowed values / effect |
| --- | --- | --- |
| `SetExecutionFeeBps` | 50 bps | 0–50; snapshotted into new orders only. |
| `SetOrderDeadlines` | 300–2,592,000 seconds | `300 <= minDuration <= maxDuration <= 2,592,000`; bounds finite expiries on new orders only. `expiresAt = 0` means no expiry and bypasses this range. |
| `SetMaxCleanupBatch` | 100 records | 1–500; caps records examined by later cleanup calls. |

Slippage is bounded to 0–1,000 bps. Read-only trees let callers choose their own iteration bounds and page size. Reactivating the same implementation preserves configuration and existing order state; initialization creates only missing store keys.

Limit does not configure a fee destination: GnoSwap ProtocolFee controls how successfully deposited fees are distributed. This Core implementation has no shared Limit order-halt switch; the global ProtocolFee halt only defers fee forwarding and does not halt a Limit fill.

## Public API

Call the permanent proxy, not `impl/v0`. Shared implementation and store interfaces are in [`types.gno`](../contracts/p/gnoswap/order/limit/v0/types.gno).

```go
func Address() address
func CreateOrder(cur realm, tokenIn, tokenOut string,
    makingAmount, takingAmount, slippageBps, expiresAt int64) uint64
func ExecuteOrder(cur realm, orderID uint64, amountIn int64,
    routeArr, quoteArr string) (actualInput int64, routerNetOutput int64)
func CancelOrder(cur realm, orderID uint64) (refundIn int64)
func CleanupExpiredOrders(cur realm, startAfterOrderID uint64,
    maxOrders int) (expired int, nextCursor uint64)

func SetExecutionFeeBps(cur realm, executionFeeBps int64)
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

`expiresAt` is a Unix timestamp in seconds (`0` means no expiry). IDs are `uint64`; token amounts, fee rates, and timestamps are `int64`. Execution requires an explicit positive per-fill `amountIn`:

```go
actualInput, routerNetOutput := ExecuteOrder(cur, orderID, amountIn, routeArr, quoteArr)
```

For `MsgCall`, pass six primitive arguments in order: `tokenIn`, `tokenOut`, `makingAmount`, `takingAmount`, `slippageBps`, and `expiresAt`. For a strict ratio with no expiry, pass both zero values explicitly, for example `CreateOrder(tokenIn, tokenOut, makingAmount, takingAmount, 0, 0)`; there is no `OrderOptions` object.

Every `ExecuteOrder` call must supply both `routeArr` and `quoteArr`; routing plans are not stored.

### Queries and pagination

- `GetOrder` returns `nil` for an unknown ID, otherwise a detached copy of the stored [`Order`](../contracts/p/gnoswap/order/limit/v0/order.gno), including terminal history. Use `MakingAmount()`, `TakingAmount()`, `ExecutionFeeBps()`, and `ExpiresAt()` to read the order-wide terms, snapshotted fee rate, and expiry; `ExpiresAt() == 0` means no expiry. `GetMinimumOutput(amountIn)` gives the minimum Router-net output for a per-fill `amountIn`, including the next cumulative execution-fee rounding boundary. `IsActive(now)` / `IsExpired(now)` report time-dependent state, and `GrossOutput() - ExecutionFee()` is cumulative owner output. Orders do not store routing plans or a ProtocolFee destination.
- `GetConfig` returns a detached copy of the current [`Config`](../contracts/p/gnoswap/order/limit/v0/config.gno), including `ExecutionFeeBps()`, `MinOrderDuration()`, `MaxOrderDuration()`, and `MaxCleanupBatch()`. It has no fee-recipient setting. Mutating a returned order or configuration cannot modify stored state.
- `GetPendingProtocolFeeAmount(tokenPath)` returns the protocol fee amount pending for that output-token path, or zero if no amount is pending. Pending fees are not order-owner funds and are not included in cancel or expiry refunds.
- `GetOrders` returns a live `rotree.ReadOnlyTree` view keyed by `plimit.OrderKey(id)`, with detached `*plimit.Order` values. Reads and iteration clone entries lazily; no full-tree copy is made. Tree mutation is rejected.
- `GetOrdersByOwner` returns the global read-only index: `plimit.OwnerOrderKey(owner, id)` maps to a `uint64` order ID. Iterate from `plimit.OwnerOrderKey(owner, cursor)` to `plimit.PrefixEnd(plimit.OwnerOrderPrefix(owner))`, skip IDs at or below the cursor, and stop after the caller's chosen page size. Terminal orders remain in both trees. Object and tree getters do not serialize JSON or comma-separated IDs.
- Cleanup examines at most `min(maxOrders, maxCleanupBatch)` records, including terminal and unexpired orders. It returns a nonzero `nextCursor` while more records remain, and 0 when exhausted. Continue when the cursor is nonzero even if `expired` is zero.

### Events and errors

Order events are `LimitOrderCreated`, `LimitOrderFilled`, `LimitOrderCompleted`, `LimitOrderCancelled`, and `LimitOrderExpired`. All include immediate-caller context (`prevAddr`, `prevRealm`); the order owner is a separate field. Creation, completion, and refund events do not imply a fixed route. Fill events include the exact supplied `routeArr` and `quoteArr` strings, distinguish Router-net output, owner output, and incremental execution fee, and report the complete routing plan. Terminal events include final accounting. Configuration changes emit `LimitOrderConfigUpdated` with `key`, `prevValue`, and `newValue`.

`LimitOrderCreated` includes `makingAmount`, `takingAmount`, `expiresAt`, and the order's snapshotted `executionFeeBps`. Limit configuration events do not change a fee destination because none is configurable. `LimitOrderFilled.executionFee` reports the incremental fee charged; `cumulativeExecutionFee` on fill/completion events reports the cumulative charge.

The `LimitProtocolFeeCollected` event's `protocolFeeAmount` is that same incremental execution fee, not an additional fee. Its `forwardedAmount` can include fees pending from earlier fills, and `pendingAmount` is the total still pending for `tokenPath` after the attempt. It emits when any of `protocolFeeAmount`, `forwardedAmount`, or `pendingAmount` is positive, including zero-current-fee fills that forward or retain a nonzero pending balance, and is omitted when all three are zero. Its exact keys are `prevAddr`, `prevRealm`, `orderId`, `tokenPath`, `protocolFeeAmount`, `forwardedAmount`, and `pendingAmount`.

Limit-order errors use stable `[GNOSWAP-ORDER-LIMIT-NNN]` codes for order-specific failures; invalid slippage is reported as `invalid slippage (max 1000 bps)`. Internal operations return errors for expected failures, and public mutating entry points panic on those errors with their string messages. A global ProtocolFee halt or a returned `AddToProtocolFee` error is specifically handled as deferred collection and does not fail the fill; unexpected dependency panics are not swallowed by that policy. Route and pool errors retain their original Router messages/codes rather than being translated to a Limit route error. Dependency errors, including access-control errors, may retain their original format. See the [domain](../contracts/p/gnoswap/order/limit/v0/errors.gno), [implementation](../contracts/r/gnoswap/order/limit/impl/v0/errors.gno), and [proxy](../contracts/r/gnoswap/order/limit/errors.gno) error definitions.

## Project layout

```text
contracts/p/gnoswap/order/limit/v0/       # domain types, interfaces, helpers, unit tests
contracts/r/gnoswap/order/limit/           # permanent proxy, store, implementation upgrades, unit tests
contracts/r/gnoswap/order/limit/impl/v0/   # implementation and unit tests
tests/scenario/limit/                     # eight limit_*_filetest.gno scenarios
tests/integration/testdata/limit_lifecycle.txtar
```

## Tests

The pure-domain tests cover proportional rounding, cumulative fee boundaries, overflow, expiry, refund-once behavior, and numeric/owner key ordering. Proxy tests cover store write authorization, extension isolation, and implementation upgrades.

The filetests in `tests/scenario/limit/` cover the order lifecycle and balances (including registered factory tokens, fee snapshots/configuration authorization, and same-version upgrades), bounded expiry cleanup, typed getter mutation isolation and owner-index pagination, slippage in both directions, backend-supplied single-route execution in `limit_order_injected_route_filetest.gno`, and multi-hop/split execution (including a mixed direct-plus-two-hop plan) in `limit_order_multi_route_filetest.gno`. Fee scenarios cover ProtocolFee settlement and deferral while preserving owner payout and token-specific pending accounting. Assertions panic on failure.

The node lifecycle fixture at `tests/integration/testdata/limit_lifecycle.txtar` submits real local transactions and checks the revised ABI, typed getters and read-only history trees, exact supplied `routeArr` and `quoteArr` in fill events, partial-fill payout, owner-only cancellation and refunds, fee snapshots across configuration changes and upgrades, ProtocolFee deposits and deferred pending fees, and rollback/refund after a minimum-output rejection. Live fills enforce the owner-net minimum through the Router, require the full requested input, verify custody balance deltas, and clear Router allowance; an external Router quote does not guarantee that the routing plan remains executable.

```sh
make test-integration TEST=order_limit_lifecycle
```

## ProtocolFee compatibility

Limit forwards its charged execution fees through the ProtocolFee realm's `AddToProtocolFee` API, which pulls tokens from Limit and registers distribution buckets. This repository's integration uses GnoSwap `test/allow-protocol-fee`. Before production deployment, use a ProtocolFee release compatible with Limit and verify that actual Limit deposits succeed on the target deployment; repository integration success alone does not establish production compatibility.

## Deployment

With compatible GnoSwap dependencies available, publish the pure package, permanent proxy, and `impl/v0` in that order. The implementation's `init` registers it with the proxy. Verify `GetImplementationPackagePath()` and `GetConfig()`, registered tokens and pools, and that Limit can successfully call ProtocolFee before accepting deposits. Users must approve the proxy address, not an implementation address.
