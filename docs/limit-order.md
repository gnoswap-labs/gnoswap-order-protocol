# Limit Order Module (`gno.land/r/gnoswap/order/limit`)

Limit orders escrow a fixed amount of an input token in exchange for an owner-net
output target. Authorized keepers execute all or part of the escrow directly
through a GnoSwap pool, choosing its fee tier and a price limit for each fill;
the owner receives output immediately, less the order's execution fee.

## Key Files

The public package is the persistent proxy at `gno.land/r/gnoswap/order/limit`.
The implementation package in this tree is
`gno.land/r/gnoswap/order/limit/impl/v0`; its `init` registers an initializer
with the proxy. Shared record types and math live in the pure package
`gno.land/p/gnoswap/order/limit/v0` (called `plimit` below). Query
`GetImplementationPackagePath()` to see which registered implementation is active.

| File | Purpose |
| --- | --- |
| [`proxy.gno`](../contracts/r/gnoswap/order/limit/proxy.gno) | Public calls and operation-level behavior |
| [`impl/v0/order.gno`](../contracts/r/gnoswap/order/limit/impl/v0/order.gno) | Order creation, owner cancellation, and expiry cleanup |
| [`impl/v0/execute.gno`](../contracts/r/gnoswap/order/limit/impl/v0/execute.gno) | Keeper fill, direct pool swap, payout, and state updates |
| [`impl/v0/swap.gno`](../contracts/r/gnoswap/order/limit/impl/v0/swap.gno) / [`swap_callback.gno`](../contracts/r/gnoswap/order/limit/swap_callback.gno) | Price-limit handling, pool deltas, and proxy-custody callback payment |
| [`impl/v0/config.gno`](../contracts/r/gnoswap/order/limit/impl/v0/config.gno) | Slippage, minimum-input, duration, and cleanup configuration |
| [`impl/v0/execution_fee.gno`](../contracts/r/gnoswap/order/limit/impl/v0/execution_fee.gno) | Fee-rate updates and ProtocolFee forwarding/pending fees |
| [`impl/v0/assert.gno`](../contracts/r/gnoswap/order/limit/impl/v0/assert.gno) | Caller, keeper, and halt checks |
| [`impl/v0/init.gno`](../contracts/r/gnoswap/order/limit/impl/v0/init.gno) | Initializes missing persistent order indexes and configuration |
| [`getter.gno`](../contracts/r/gnoswap/order/limit/getter.gno) | Pending-order, config, index, and pending-fee queries |
| [`upgrade.gno`](../contracts/r/gnoswap/order/limit/upgrade.gno) | Implementation registration and activation |
| [`v0/order.gno`](../contracts/p/gnoswap/order/limit/v0/order.gno) | Order terms, per-fill minimum, and accounting |
| [`v0/math.gno`](../contracts/p/gnoswap/order/limit/v0/math.gno) | Ratio rounding and cumulative execution-fee math |
| [`v0/config.gno`](../contracts/p/gnoswap/order/limit/v0/config.gno) | Domain configuration values |
| [`keeper.gno`](../contracts/r/gnoswap/order/keeper/keeper.gno) | Shared keeper roles and target-function policy |
| [`halt.gno`](../contracts/r/gnoswap/order/halt/halt.gno) | Shared operation halt switches |

## Public Calls

Write signatures include the leading `cur realm`; Gno callers pass `cross(cur)`.
Getters are read-only and have no realm parameter. Types qualified with `plimit`
come from `gno.land/p/gnoswap/order/limit/v0`; `rotree` is the read-only B+tree type
used by index queries.

### Order Operations

```go
CreateOrder(cur realm, tokenIn, tokenOut string, makingAmount, takingAmount, slippageBps, expiresAt int64) uint64
ExecuteOrder(cur realm, orderID uint64, maxAmountIn int64, poolFee uint32, sqrtPriceLimitX96 string) (int64, int64)
CancelOrder(cur realm, orderID uint64) int64
CleanupExpiredOrders(cur realm, startAfterOrderID uint64, maxOrders int) (int, uint64)
CleanupExpiredOrdersByIDs(cur realm, orderIDs string) (int, string)
CollectPendingExecutionFee(cur realm, tokenPath string) (int64, int64)
```

`ExecuteOrder` returns `(actualInput, poolOutput)`. The second value is before
the Limit execution fee; it is not the amount credited to the owner.

`CollectPendingExecutionFee` returns `(forwardedAmount, pendingAmount)` in raw
token units. Anyone can call it; only the ProtocolFee realm receives funds.

### Configuration

Admin/governance configuration entry points:

```go
SetExecutionFeeRate(cur realm, executionFeeRate int64)
SetMaxSlippageBps(cur realm, maxSlippageBps int64)
SetMinMakingAmount(cur realm, minMakingAmount int64)
SetOrderDeadlines(cur realm, minDuration, maxDuration int64)
SetMaxCleanupBatchSize(cur realm, maxCleanupBatchSize int64)
```

### Queries

```go
Address() address
GetImplementationPackagePath() string

// Configuration
GetConfig() *plimit.Config
GetExecutionFeeRate() int64
GetMaxSlippageBps() int64
GetMinMakingAmount() int64
GetOrderDeadlines() (minDuration int64, maxDuration int64)
GetMaxCleanupBatchSize() int64

// Orders
GetNextOrderID() uint64
ExistsOrder(orderID uint64) bool
GetOrder(orderID uint64) *plimit.Order
GetOrders() *rotree.ReadOnlyTree
GetOrdersByOwner() *rotree.ReadOnlyTree

// Execution fees
GetPendingExecutionFeeAmount(tokenPath string) int64
GetPendingExecutionFees() *rotree.ReadOnlyTree
```

Settled orders are absent from the pending-order indexes, `ExistsOrder` returns
`false`, and `GetOrder` returns `nil`.

Read-only trees are live views of the store, keyed with the `plimit` key helpers.
Writes through a view panic, and `GetOrders` returns a copy of every order it
yields. For one owner's orders, iterate `GetOrdersByOwner` from
`OwnerOrderPrefix(owner)` to `PrefixEnd(prefix)`.

| Getter | Key | Value |
| --- | --- | --- |
| `GetOrders` | `OrderKey(orderID)` | `*plimit.Order` |
| `GetOrdersByOwner` | `OwnerOrderKey(owner, orderID)` | `uint64` order ID |
| `GetPendingExecutionFees` | token path | `int64` amount |

### Implementation Management

```go
UpgradeImpl(cur realm, packagePath string)
RegisterInitializer(cur realm, initializer func(_ int, rlm realm, orderStore plimit.ILimitOrderStore) plimit.ILimitOrder)
```

`UpgradeImpl` requires admin/governance authorization. `RegisterInitializer` is
for implementation packages under the Limit realm path, not ordinary order
callers.

## Pool Whitelist

Limit uses its own list in the independent
[`gno.land/r/gnoswap/order/whitelist`](../contracts/r/gnoswap/order/whitelist/state.gno)
realm; the list is separate from DCA's. The whitelist realm exposes these calls
(write calls include `cur realm`; callers pass `cross(cur)`):

```go
AddWhitelistedPool(cur realm, target, poolPath string)
RemoveWhitelistedPool(cur realm, target, poolPath string)
IsWhitelistedPool(target, poolPath string) bool
GetWhitelistedPools(target string) *rotree.ReadOnlyTree
HasWhitelistedPool(target, tokenIn, tokenOut string) bool
```

Pass `"limit"` (`whitelist.TargetLimit`) for Limit. Its list starts empty;
adding an existing pool path (`token0:token1:fee`) explicitly enables that pool
for Limit. No prior DCA proxy-owned pool list is implicitly migrated.
`GetWhitelistedPools` returns the selected target's read-only `poolPath -> true`
tree; `HasWhitelistedPool` reports whether an existing direct pool for the pair
is allowed.

Admin or governance may manage the list. Other callers need role 3,
`PoolManagerRole` (`POOL_MANAGER`), assigned to the add/remove
selectors on the whitelist realm path
`gno.land/r/gnoswap/order/whitelist` (not the Limit path). Changes emit
`OrderWhitelistedPoolUpdated`, including the `target` attribute.

The same role intentionally manages both DCA and Limit whitelists and
[DCA's token minimums and pair price limits](dca-order.md#manager-settings).
There is no target-specific manager-role split; role 3 alone does not authorize
order execution or force cancellation.

Order creation requires at least one allowed existing direct pool for the
token pair. Each fill also checks that the specifically selected fee-tier pool
is allowed, so removing that pool prevents further fills that select it.
Removing a pool does not disable owner cancellation or keeper expiry cleanup:
both remain available to refund the remaining input.

## Creation Terms and Configuration

`CreateOrder` takes raw token units. The caller approves the Limit realm at
[`Address()`](../contracts/r/gnoswap/order/limit/state.gno) for `makingAmount`;
creation transfers that full input amount into Limit custody. It does not spend
a token allowance for `tokenOut`. The pair must have at least one existing
direct pool allowed by the Limit whitelist (see [Pool Whitelist](#pool-whitelist)).

The order records the owner, token paths, `makingAmount`, `takingAmount`,
`slippageBps`, creation/expiry timestamps, and the current execution-fee rate.
Creation requires:

- Both token paths are registered, nonempty, and different.
- `makingAmount` and `takingAmount` are positive, and `makingAmount` is at
  least the configured minimum input amount.
- `slippageBps` is in `[0, GetConfig().MaxSlippageBps()]`; the default cap is
  1,000 bps (10%).
- `expiresAt` is positive, later than the current time, and its duration from
  creation is within the configured minimum and maximum.

The v0 defaults are a 100-raw-unit minimum input, 300–2,678,400 seconds
(5 minutes–31 days) for order duration, a 15-bps execution fee, a 1,000-bps
maximum slippage, and a 100-order cleanup batch. These are initial defaults,
not fixed protocol limits. The execution-fee rate is bounded to 0–1,000 bps;
the cleanup batch setting is bounded to 1–500. `SetMinMakingAmount` requires
a positive value, and `SetOrderDeadlines` a positive minimum with maximum at
least the minimum.

The 31-day maximum provides one day of timing headroom for the frontend's
30-day option. The frontend calculates expiry using the browser clock; if
simulation uses an earlier block timestamp, the remaining duration can exceed
30 days and fail validation against an exact 30-day maximum. The frontend
option remains 30 days.

Initialization preserves existing stored configuration. Upgrading the
implementation alone does not change an existing deployment's maximum duration.
To apply the 31-day policy there, an authorized administrator must call
`SetOrderDeadlines` with the current minimum duration and a maximum of
`2678400` seconds.

`SetMaxSlippageBps` accepts 0–10,000 bps (0–100%), inclusive, and is available
to admin or governance even while order operations are halted. Zero permits
only zero-slippage orders; 10,000 allows orders with a zero ratio-based minimum,
but execution still requires positive pool output. Updates emit
`LimitOrderConfigUpdated` with key `maxSlippageBps` and the previous/new values.
Read the current cap through `GetConfig().MaxSlippageBps()`.
Invalid order slippage retains error code `GNOSWAP-ORDER-LIMIT-006` and reports
the current cap and submitted slippage in basis points; for example,
`max 2001 bps, got 2002 bps`.

Minimum-input, maximum-slippage, and deadline configuration is checked when
creating an order; existing orders keep their terms and expiry. Lowering the
slippage cap does not change an existing order's slippage or minimum output.
The fee rate is snapshotted per order, so later rate changes affect new orders
only.

## Price Rule and Fill Accounting

`makingAmount` is the escrowed input and `takingAmount` is the target owner-net
output at the original ratio, before applying permitted slippage. For a fill
of `fillInput` (the actual input consumed, not `maxAmountIn`), the minimum
output to the owner is rounded up:

```text
ceil(takingAmount * fillInput * (10,000 - slippageBps)
     / (makingAmount * 10,000))
```

The check is on output **after the Limit execution fee**. After the pool swap,
Limit verifies the actual input and output against its custody balance deltas,
then applies the owner-net minimum to the actual input consumed. The execution
fee includes the order's next cumulative fee-rounding boundary. If the minimum
is not met, the entire transaction reverts, including the swap.

A fill must request `0 < maxAmountIn <= RemainingInput()`, and the order must
still be unexpired. With a zero price limit (`"0"`), the pool must consume
exactly `maxAmountIn`; otherwise the fill reverts. With a nonzero price limit,
a successful fill may consume less, but must consume a positive amount and
meet the owner-net minimum for that actual input.

Successful fill accounting increments `FilledInput` by the actual input,
`GrossOutput` by the pool output, and cumulative `ExecutionFee` by the fee
delta. If the order is fully filled it is removed from both pending indexes.
Otherwise the unspent input remains escrowed for another fill until expiry or
cancellation.

## Pool Selection and Price Limits

The order stores no pool. Each `ExecuteOrder` caller supplies `poolFee`,
selecting one direct pool for the order's `tokenIn`/`tokenOut` pair. The selected
pool must be allowed by the Limit whitelist at fill time. Limit calls
`pool.Swap` directly; it does not use Router, find the best pool, or accept route
arrays, quote shares, multi-hop paths, or split routes. No Router swap fee is
charged. Different allowed fee tiers can be used for later fills as liquidity
changes.

`sqrtPriceLimitX96` is a decimal string:

- `"0"` selects the default directional pool-price bound and requires the full
  requested `maxAmountIn` to be consumed.
- A nonzero value sets the pool's price limit and permits a partial spend of
  `maxAmountIn`. The pool validates the bound for its current price and swap
  direction. It does not replace the order's owner-net output check.

The pool callback pays input directly from the Limit proxy's custody, capped
at `maxAmountIn`; there is no input allowance to Router. The
`LimitOrderFilled` event retains a `route` field formatted as
`TOKEN_IN:TOKEN_OUT:FEE` for the single pool used.

See the [forward price-limit fill and residual completion](../tests/scenario/limit/limit_single_forward_filetest.gno),
[reverse price-limit fill](../tests/scenario/limit/limit_single_reverse_filetest.gno),
[execution policy](../tests/scenario/limit/limit_single_policy_filetest.gno),
and [minimum-output rejection](../tests/scenario/limit/limit_slippage_rejected_minimum_filetest.gno)
scenarios.

## Execution Fees and Payout

The order snapshots `executionFeeRate` at creation, in basis points of
cumulative pool output. The cumulative fee is
`floor(cumulativePoolOutput * rate / 10,000)`; each fill charges only the
increase over the fee already recorded. This cumulative rounding prevents
splitting fills from reducing the total fee.

After a successful fill, Limit transfers `poolOutput - feeDelta` in
`tokenOut` directly to the owner. The keeper is not paid from the fill. Limit
forwards the fee delta to the ProtocolFee realm. If ProtocolFee collection is
halted or rejects collection, Limit records the amount as pending by output
token and keeps those tokens in custody; this does not block the fill or owner
payout. A later fill with that same output token retries the accumulated amount,
even if that fill's own fee is zero. Alternatively, anyone can call
`CollectPendingExecutionFee` to forward it without another fill, including after
the final order has completed. Cancellation and expiry cleanup do not remove
pending execution fees. Query a token's held amount with
`GetPendingExecutionFeeAmount(tokenPath)`.

Standalone collection respects Limit/global withdrawal halts, but not execution
halts. While ProtocolFee collection is halted, the shared collector retains the
pending amount and returns `(0, pendingAmount)` without emitting an event.
An empty balance or a rejected collection also emits no standalone collection
event; rejected fees remain pending.

Successful standalone collection emits `LimitExecutionFeeCollected` with
`orderId=0` and `executionFeeAmount=0`, plus `prevAddr`, `prevRealm`, `tokenPath`,
`forwardedAmount`, and `pendingAmount`. The zero order ID identifies token-level
collection of already-earned fees, not a new fill or an order record to look up.
Fill-triggered collection continues to carry the real order ID and fee delta.

After a partial fill, every positive input remainder stays escrowed and indexed,
regardless of its size. There is no automatic refund or completion for small
remainders. An authorized keeper can fill the remaining input while the order
is unexpired. The owner can cancel before or after expiry; expired remainders
are automatically refunded by the keeper through `CleanupExpiredOrders`.

## Cancellation and Expiry Cleanup

The owner can cancel a pending order before or after expiry. Cancellation
refunds its remaining input, removes both pending indexes, and returns the
refunded amount. It does not undo completed fills or affect separately pending
execution fees. An order expires when `now >= expiresAt` and can no longer be
filled. The keeper automatically calls `CleanupExpiredOrders` for expired
orders to refund their remaining input and remove both pending indexes.

`CleanupExpiredOrders` is public and sends input refunds to order owners, not to
the cleanup caller. It scans pending order IDs in ascending order after
`startAfterOrderID`. A call examines at most
`min(maxOrders, MaxCleanupBatchSize)` records, whether or not they are expired;
its first return value counts expired orders refunded, not records scanned. If
more records remain, the second return value is the last examined ID to pass as
the next cursor. A nonzero cursor can be returned even when that page refunded
nothing. Continue with returned cursors until the cursor is `0`. The configured
scan cap bounds records examined per call; increasing `maxOrders` cannot bypass
it.

If an expired order's remaining input exceeds the Limit proxy's token balance,
cleanup skips that order without changing its state or either pending index.
It emits `LimitOrderCleanupInsufficientBalance`; the record still counts toward
the scan limit, and a cursor may advance past it. A fresh scan from an earlier
cursor can retry the skipped order after the missing balance is restored.
Cleanup can continue to later expired orders and refund any that are sufficiently
funded.

`CleanupExpiredOrdersByIDs` is a public alternative that examines only the supplied
IDs, without scanning intervening live orders. Pass a strictly increasing,
comma-separated list of canonical positive decimal IDs, for example `"3,9,12"`.
The list is bounded by `MaxCleanupBatchSize` (and the 500-order hard cap).
An empty string returns `(0, "")`; invalid input reverts before any refunds.
Missing or already-settled IDs are ignored. The result is
`(expiredCount, retryOrderIDs)`, where the retry CSV contains existing unexpired
or underfunded orders. Refunds still go to the owners, never the cleanup caller.

Owner cancellation is different: it does not skip an underfunded refund. It
attempts the transfer directly, so insufficient proxy balance makes
`CancelOrder` panic/revert and rolls back the cancellation.

## Authorization, Halts, and Upgrades

`ExecuteOrder` checks the immediate caller of the Limit realm against the shared
keeper policy for the `ExecuteOrder` selector on the Limit target. Authorization
is based on that caller, not the transaction's origin signer. Admin/governance
has no implicit fill bypass; the immediate caller must independently be
authorized by the keeper policy.

The shared halt controls apply to Limit operations as follows:

| Halt operation | Blocked calls |
| --- | --- |
| `execute` | `CreateOrder`, `ExecuteOrder` |
| `withdraw` | `ExecuteOrder`, `CancelOrder`, `CleanupExpiredOrders`, `CleanupExpiredOrdersByIDs`, `CollectPendingExecutionFee` |

Either an execute or withdraw halt blocks fills. Only the execute halt blocks
new orders; creation remains allowed during a withdraw-only halt.

A halt for `all` also applies to Limit. These checks apply to admins and keepers
as well: an admin cannot bypass a halted operation. ProtocolFee collection halt
is separate; it makes execution fees pending but does not halt Limit fills.

The Limit proxy owns the persistent store and exposes stable entry points. The
first implementation registered under the Limit package path becomes active;
admin/governance can use `UpgradeImpl` to activate a previously registered
implementation by package path. Implementations use the proxy's shared store,
so an upgrade changes the active code without replacing the pending-order
indexes, configuration, order IDs, or pending execution-fee balances.

## Pitfalls

- Treat `takingAmount` as an owner-net ratio target. The returned
  `poolOutput` is before the Limit fee and may be larger than the minimum
  the owner must receive.
- Do not assume Limit finds the best pool or supports Router route plans;
  every fill uses the caller-supplied fee tier for the order's direct pair.
- Use the returned `actualInput` for fill accounting. A nonzero price limit can
  leave part of `maxAmountIn` unspent; `"0"` requires full consumption.
- The keeper handles expired-order refunds through cleanup. Owners can also
  cancel expired orders, and anyone may call `CleanupExpiredOrders`.
- Cleanup pages advance over live records too, and a page with zero expired
  orders may still require another cursor call.
- Do not substitute the current global fee configuration for an existing
  order's snapshot, or treat pending ProtocolFee amounts as order principal.

## Relevant Scenarios

- [Creation escrow and configuration](../tests/scenario/limit/limit_creation_escrow_filetest.gno)
- [Slippage and owner-net minimum](../tests/scenario/limit/limit_slippage_forward_filetest.gno)
- [Configurable slippage cap and preserved order terms](../tests/scenario/limit/limit_slippage_policy_filetest.gno)
- [Direct pool price-limit fills and residual completion](../tests/scenario/limit/limit_single_forward_filetest.gno), [reverse direction](../tests/scenario/limit/limit_single_reverse_filetest.gno)
- [Direct pool execution policy](../tests/scenario/limit/limit_single_policy_filetest.gno)
- [Fee snapshot](../tests/scenario/limit/limit_fee_snapshot_filetest.gno)
- [Pending-fee retry](../tests/scenario/limit/limit_pending_fee_flush_filetest.gno)
- [Small remainders, later fills, cancellation, and expiry cleanup](../tests/scenario/limit/limit_small_remainders_filetest.gno)
- [Expiry lifecycle](../tests/scenario/limit/limit_expiry_lifecycle_filetest.gno)
- [Cleanup cursor and page bound](../tests/scenario/limit/limit_cleanup_cursor_filetest.gno), [scan cap across live records](../tests/scenario/limit/limit_cleanup_scan_limit_filetest.gno)
- [Halt matrix](../tests/scenario/limit/limit_halt_matrix_filetest.gno)
- [Upgrade round trip](../tests/scenario/limit/limit_upgrade_round_trip_filetest.gno)
- [Cleanup skips an underfunded expired order](../tests/scenario/limit/limit_cleanup_insufficient_balance_filetest.gno)
