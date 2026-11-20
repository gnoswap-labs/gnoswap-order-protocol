# DCA Order Module (`gno.land/r/gnoswap/order/dca`)

The DCA proxy escrows users' input tokens and groups orders into scheduled
rounds. A keeper executes each due group as one direct-pool swap through
`gno.land/r/gnoswap/pool` (not the router, so no router fee applies); orders
accrue their share of the whole output, and each payout deducts the DCA
execution fee at the rate the order snapshotted when it was created.

## Key Files

The public package is the persistent proxy at `gno.land/r/gnoswap/order/dca`.
The implementation package in this tree is
`gno.land/r/gnoswap/order/dca/impl/v0`; its `init` registers an initializer with
the proxy. Shared record types and math live in the pure package
`gno.land/p/gnoswap/order/dca/v0` (called `pdca` below). Query
`GetImplementationPackagePath()` to see which registered implementation is
active.

| File | Purpose |
| --- | --- |
| [`proxy.gno`](../contracts/r/gnoswap/order/dca/proxy.gno) | Public state-changing entry points and their caller rules |
| [`getter.gno`](../contracts/r/gnoswap/order/dca/getter.gno) | Public reads, quotes, and pagination |
| [`state.gno`](../contracts/r/gnoswap/order/dca/state.gno) / [`store.gno`](../contracts/r/gnoswap/order/dca/store.gno) | Proxy-owned KV store, escrow address, and data shared by implementation versions |
| [`upgrade.gno`](../contracts/r/gnoswap/order/dca/upgrade.gno) | Implementation registration and activation |
| [`impl/v0/order.gno`](../contracts/r/gnoswap/order/dca/impl/v0/order.gno) | Order creation, input escrow, cancellation, and individual claims |
| [`impl/v0/execute.gno`](../contracts/r/gnoswap/order/dca/impl/v0/execute.gno) | Due-round execution, swap, accumulator update, and output accounting |
| [`impl/v0/pool_selection.gno`](../contracts/r/gnoswap/order/dca/impl/v0/pool_selection.gno) | Direct-pool discovery, quote ranking, and execution selection using the shared whitelist |
| [`impl/v0/manager.gno`](../contracts/r/gnoswap/order/dca/impl/v0/manager.gno) / [`price_limit.gno`](../contracts/r/gnoswap/order/dca/impl/v0/price_limit.gno) | Per-token minimum order sizes, pair price limits, and their conversion to swap price limits |
| [`impl/v0/claim_group_orders.gno`](../contracts/r/gnoswap/order/dca/impl/v0/claim_group_orders.gno) | Bounded group claims and order-ID cursor paging |
| [`impl/v0/execution_fee.gno`](../contracts/r/gnoswap/order/dca/impl/v0/execution_fee.gno) | DCA execution-fee rate and protocol-fee forwarding |
| [`impl/v0/config.gno`](../contracts/r/gnoswap/order/dca/impl/v0/config.gno) / [`consts.gno`](../contracts/r/gnoswap/order/dca/impl/v0/consts.gno) | Configuration validation and v0 defaults |
| [`v0/group.gno`](../contracts/p/gnoswap/order/dca/v0/group.gno), [`order.gno`](../contracts/p/gnoswap/order/dca/v0/order.gno), [`math.gno`](../contracts/p/gnoswap/order/dca/v0/math.gno), [`execution_log.gno`](../contracts/p/gnoswap/order/dca/v0/execution_log.gno) | Shared group/order state, payout math, and execution-log lifecycle |

## Public Calls

Write signatures include the leading `cur realm`; Gno callers pass `cross(cur)`.
Getters are read-only and have no realm parameter. Types qualified with `pdca`
come from `gno.land/p/gnoswap/order/dca/v0`; `rotree` is the read-only B+tree type
used by index queries.

### Order Operations

```go
CreateOrder(cur realm, inputToken, outputToken string, interval, slotOffset, amountPerExecution, executionCount int64) uint64
ExecuteGroup(cur realm, groupID string, expectedAmountIn, amountOutMin, minOrderAmountOut int64) (int64, int64)
Claim(cur realm, orderID uint64) int64
CancelOrder(cur realm, orderID uint64) (int64, int64)
ClaimGroupOrders(cur realm, groupID string, startAfterOrderID uint64, maxOrderCount int) (int, uint64)
ForceCancelOrder(cur realm, orderID uint64) (int64, int64)
CollectPendingExecutionFee(cur realm, tokenPath string) (int64, int64)
```

`ExecuteGroup` returns the actual input traded and output credited to orders,
before their execution fees.
`CancelOrder` and `ForceCancelOrder` return refunded input, then output paid.
`ClaimGroupOrders` returns the updated-order count, then the next cursor.
`CollectPendingExecutionFee` returns the execution fee forwarded to the
protocol-fee realm, then the amount left pending.

### Configuration

Admin/governance configuration entry points:

```go
SetExecutionFeeRate(cur realm, executionFeeRate int64)
SetOrderLimits(cur realm, minAmountPerExecution, maxExecutionCount int64)
AddAllowedInterval(cur realm, interval int64)
RemoveAllowedInterval(cur realm, interval int64)
SetMinExecutionGapRate(cur realm, minExecutionGapRate int64)
SetMaxClaimBatchSize(cur realm, maxClaimBatchSize int64)
SetMaxPoolPriceDeviationRate(cur realm, maxPoolPriceDeviationRate int64)
SetMaxPairPriceLimitAge(cur realm, maxPairPriceLimitAge int64)
SetSlotStep(cur realm, interval, slotStep int64)
```

Admin, governance, or the `POOL_MANAGER` role manages the independent
pool whitelist through
[`gno.land/r/gnoswap/order/whitelist`](../contracts/r/gnoswap/order/whitelist/whitelist.gno)
(see [Pool Whitelist](#pool-whitelist)). DCA minimum-input and price-limit
settings remain on the DCA realm and use the same role:

```go
SetTokenMinAmountPerExecution(cur realm, tokenPath string, minAmountPerExecution int64)
SetPairPriceLimit(cur realm, inputToken, outputToken, minOutputPerInputX128 string)
```

### Queries

```go
Address() address
GetImplementationPackagePath() string

// Configuration
GetConfig() *pdca.Config
GetExecutionFeeRate() int64
GetMaxExecutionCount() int64
GetAllowedIntervals() []int64
IsAllowedInterval(interval int64) bool
GetSlotStep(interval int64) int64
GetMinExecutionGapRate() int64
GetMaxClaimBatchSize() int64
GetMaxPoolPriceDeviationRate() int64
GetMaxPairPriceLimitAge() int64

// Orders
GetNextOrderID() uint64
ExistsOrder(orderID uint64) bool
GetOrder(orderID uint64) (*pdca.Order, error)
GetOrders() *rotree.ReadOnlyTree
GetOrdersByOwner() *rotree.ReadOnlyTree
GetOrderIDsByOwner(owner address, startAfterID uint64, count int) []uint64
GetClaimableAmount(orderID uint64) int64
GetOrderExecutionLogs(orderID uint64, count int) ([]*pdca.ExecutionLog, error)
GetExecutionLogs() *rotree.ReadOnlyTree

// Groups
ExistsGroup(groupID string) bool
GetGroup(groupID string) (*pdca.Group, error)
GetGroups() *rotree.ReadOnlyTree
GetGroupRoundMarks(groupID string) *rotree.ReadOnlyTree
GetOrdersByGroup() *rotree.ReadOnlyTree
GetOrderAmountsByGroup() *rotree.ReadOnlyTree
GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) []uint64
GetScheduledGroups() *rotree.ReadOnlyTree
GetExecutableGroups(cursor string, count int) ([]*pdca.Group, error)
GetExecutionQuote(groupID string) string
// Manager settings
GetTokenMinAmountPerExecution(tokenPath string) int64
GetMinAmountPerExecution(tokenPath string) int64
GetTokenMinAmountsPerExecution() *rotree.ReadOnlyTree
GetPairPriceLimit(inputToken, outputToken string) (string, int64)
GetPairPriceLimits() *rotree.ReadOnlyTree

// Execution fees
GetPendingExecutionFeeAmount(tokenPath string) int64
GetPendingExecutionFees() *rotree.ReadOnlyTree
```

Read-only trees are live views of the store, keyed as below with the `pdca` key
helpers. Writes through a view panic, and views of orders, groups, and round
marks return a copy of every entry they yield. Group copies from `GetGroup`,
`GetGroups`, and `GetExecutableGroups` leave out the round marks, so reading a
group costs the same however many marks its orders created; read the marks
through `GetGroupRoundMarks`.

A `vm/qeval` query prints a tree only as a pointer, so off-chain callers collect
the page they need inside the expression, e.g. group IDs:

```go
func() []string { out := []string{}; GetGroups().IterateByOffset(0, 50, func(key string, _ any) bool { out = append(out, key); return false }); return out }()
```

Callers page a view through
`Iterate`, `IterateByOffset`, or their reverse forms; for an owner's or group's
entries, iterate from the prefix to `pdca.PrefixEnd(prefix)`.

| Getter | Key | Value |
| --- | --- | --- |
| `GetOrders` | `OrderKey(orderID)` | `*pdca.Order` |
| `GetOrdersByOwner` | `OwnerOrderKey(owner, orderID)` | `uint64` order ID |
| `GetExecutionLogs` | `ExecutionLogKey(orderID, firstRound)` | `uint64` last round |
| `GetGroups` | group ID | `*pdca.Group` |
| `GetGroupRoundMarks` | `RoundKey(round)` | `*pdca.RoundMark` (`nil` tree for a missing group) |
| `GetOrdersByGroup` | `GroupOrderKey(groupID, orderID)` | `uint64` order ID |
| `GetOrderAmountsByGroup` | `GroupOrderAmountKey(groupID, executionFeeRate, amountPerExecution, orderID)` | `uint64` end round |
| `GetScheduledGroups` | `ScheduleKey(nextExecutionTimestamp, groupID)` | group ID |
| `GetTokenMinAmountsPerExecution` | token path | `int64` minimum |
| `GetPairPriceLimits` | `PairKey(inputToken, outputToken)` | `*pdca.PairPriceLimit` |
| `GetPendingExecutionFees` | token path | `int64` amount |

### Implementation Management

```go
UpgradeImpl(cur realm, packagePath string)
RegisterInitializer(cur realm, initializer func(_ int, rlm realm, dcaStore pdca.IDCAOrderStore) pdca.IDCAOrder)
```

`UpgradeImpl` requires admin/governance authorization. `RegisterInitializer` is
for implementation packages under the DCA realm path, not ordinary order
callers.

## Groups, Creation, and Escrow

A group aggregates active orders with the same ordered token pair, interval, and
slot offset. Its ID is `inputToken:outputToken:interval:slotOffset`;
reverse-direction orders or orders at another slot are separate groups. Each
round swaps the sum of active orders' `amountPerExecution` in one trade.

`CreateOrder` requires distinct tokens with at least one whitelisted direct pool,
a price limit for the order's direction (DCA-027 otherwise), an allowed interval
and slot, `amountPerExecution` of at least `GetMinAmountPerExecution(inputToken)`
(the larger of the global and the token minimum), and an execution count in
`[1, maxExecutionCount]`. It also requires
approval of the DCA proxy's `Address()` for `amountPerExecution *
executionCount`. That full input amount is transferred into proxy escrow at
creation; there is no separate token-denominated creation fee. GNOT attached as
native coin is not accepted.

`DCAOrderCreated` also reports `referenceAmountOut`: the output of selling the
whole deposit at once when the order is placed, quoted like a round (DrySwap on
the best whitelisted direct pool, within the pair price limit), net of the
order's execution fee (`floor(output * executionFeeRate / 10,000)`). The fee is
deducted up front so that the baseline bears the same fee as the output the
owner receives, and the two are directly comparable. It is `0` when no
whitelisted pool can absorb the whole deposit within the price limit. It does
not affect execution.

The order snapshots the execution fee rate in effect at creation
(`Order.ExecutionFeeRate`, also reported by `DCAOrderCreated`) and keeps it for
its lifetime; a later `SetExecutionFeeRate` applies only to orders created
afterwards. Each round checks the order's output at that rate (see
[Minimum Output per Order](#minimum-output-per-order)).

An order joins the group's next round and participates in the next
`executionCount` rounds: its range is `(startRound, endRound]`, where
`startRound` is the group's current executed-round count. A new or idle group is
scheduled at the first matching slot at or after creation; an order joining an
already active group keeps that group's next scheduled execution. Creation
records an end-round mark so payout can stop at the order's own final round.

Creation also allocates one execution-log entry per three rounds (the final
entry may cover one or two). Each describes its round range and per-round input;
swap results are emitted in `DCAGroupExecuted` events rather than stored in each
log. The creator pays the chain storage deposit up front. A log is released only
after all its rounds execute, unless its order is finalized; freeing it refunds
the storage deposit to the transaction signer who caused the release. This
storage refund is separate from input-token escrow. See
[`execution_log.gno`](../contracts/p/gnoswap/order/dca/v0/execution_log.gno) and
the [log lifecycle
scenario](../tests/scenario/dca/dca_execution_log_lifecycle_filetest.gno).

## Slots and Late Rounds

A group's scheduled times satisfy `unixTimestamp % interval == slotOffset`.
`slotOffset` must be in `[0, interval)` and a multiple of the interval's slot
step. v0 initially allows 60-second, hourly, daily, weekly, and fixed 30-day
intervals; their initial slot steps are respectively 60 seconds, one hour, one
hour, one day, and one day. Daily slots are UTC offsets from midnight. Weekly
boundaries are Thursday 00:00 UTC (the Unix epoch began on a Thursday); the
30-day interval is a fixed epoch-based cycle, not a calendar month.

`SetSlotStep` requires a positive divisor of the interval; a step equal to the
interval allows only offset 0. Changing a step only changes validation for new
orders—existing groups keep their slots. Removing an allowed interval blocks new
orders using it, but its existing groups continue; at least one interval must
remain allowed. Re-adding an interval starts with only slot 0.

A keeper execution runs **one** round, even when several interval slots were
missed. The next time remains on the original cadence: missed slots are skipped
rather than batched or used for immediate catch-up. `minExecutionGapRate` sets
an additional minimum delay after an actual execution, as basis points of the
interval, rounded up to seconds. The next scheduled slot must be both later than
now and at least that gap away; if a cadence slot falls inside the gap, it is
skipped. v0 starts at 5,000 bps (half an interval); zero disables the additional
gap. A new or restarted idle group is scheduled from creation time rather than
inheriting a stale slot.

`GetExecutableGroups("", count)` returns due groups oldest-first. Continue
paging with `pdca.FormatScheduleCursor` for the last result; this cursor fixes a
position in the schedule index. An `execute` or `withdraw` halt for `dca` or
`all` makes this getter return no groups.

## Execution, Pool Choice, and Quotes

`ExecuteGroup` is restricted to callers authorized for the `ExecuteGroup`
selector under `gno.land/r/gnoswap/order/keeper`'s DCA keeper role. At execution
time, the implementation selects one whitelisted direct pool for the pair. Every
quote and swap uses the pair price limit as the pool's price limit (see
[Manager Settings](#manager-settings)): a pair direction without a limit has no
eligible pool, and a pool whose price is already past the limit is ineligible
without a simulation. With multiple whitelisted pools it simulates the full
round input against each eligible pool, within the limit, and chooses the
highest output; equal quotes keep the lower fee tier. The limit bounds the
ticks a simulation or swap crosses, so a pool without liquidity near its price
costs bounded gas and is simply ineligible when it cannot fill the round;
liquidity outside the current tick still counts. It does not route through
multiple pools. A lone whitelisted pool is used directly without a preliminary
quote, but its swap must still consume the full input within the limit.
If no whitelisted pool can fill the round, or the pair has none, execution
reverts.

`GetExecutionQuote(groupID)` returns JSON including the current `amountIn`,
selected pool, expected output, the highest fee rate of the orders it sells, an
estimate of the orders' execution fees on that output and of what is left for
the orders, the pair price limit (`minOutputPerInputX128`, `"0"` when unset, and
`priceLimitUpdatedAt`), and each candidate's quote or ineligibility reason. It
quotes every eligible whitelisted pool, even when only one exists.
The quote's `executable` flag is true only when the group has input, is due, and
neither halt operation is active for `dca` or `all`. It does not guarantee that
a pool can execute the round.
`expectedAmountOut` is the pool output, all of it credited to the orders.
`executionFeeRate` is the highest fee rate of the orders the next round sells
(`0` when none does); `expectedOrderAmountOut` is
`floor(expectedAmountOut * (10,000 - executionFeeRate) / 10,000)` and
`expectedExecutionFeeAmount` is the rest. These are estimates, not bounds:
orders pay their own rates when paid out, and each rounds its own cumulative
fee, so the fees they pay on the round's output can exceed
`expectedExecutionFeeAmount`. For example, two orders of 4 input units at
1,000 bps, each already paid 9 gross output, earn 3 each from a round with
output 6: the quote estimates a fee of 1, but each order pays
`floor(12 * 1,000 / 10,000) - floor(9 * 1,000 / 10,000) = 1`, 2 in total.
Keepers derive `amountOutMin` from `expectedAmountOut` and the per-order check
fields, not from these estimates. The per-order check fields are described in
[Minimum Output per Order](#minimum-output-per-order).
Unknown groups return an empty string, and a due group may still fail execution
if the pool state changes.

The keeper should pass the quote's `amountIn` as `expectedAmountIn`, and derive
`amountOutMin` from `expectedAmountOut` using its chosen slippage tolerance.
Whenever the quoted-input check is enabled, `expectedAmountIn` must equal the
group's current aggregate `orderAmount`; only `(expectedAmountIn, amountOutMin)
== (0, 0)` skips that check and disables the output floor. Otherwise
`amountOutMin` is checked against the pool swap output, before any execution fee. If an order is added or cancelled after quoting, a positive
stale input amount reverts; the contract does not scale the old output floor to
the new group size. The keeper must quote again. A request for a round already
executed fails the due-time check, preventing a retry from running it twice.

The round calls `pool.Swap` with the price limit derived from the pair price
limit and must spend its full input within it rather than partially fill. The swap callback comes from the proxy's
`NewSwapCallback`, so it transfers the input as the escrow itself and the escrow
never grants an allowance. Only the escrow's own current realm can create the
callback, and it pays only when the pool calls it, during a round, once, and
only a positive input of the sold token with no positive output, at most the
round input (otherwise `invalid swap callback`). The keeper receives no input or output token;
`ExecuteGroup` returns the actual input traded and output credited to orders.
The round charges no fee; it forwards the execution fee earlier payouts left
pending for its output token (see [Execution Fees and Payout](#execution-fees-and-payout)).

## Minimum Output per Order

Every order a round sells must be credited at least `max(1,
minOrderAmountOut)` of output after its execution fee, in the output token's
smallest unit, by that round. The keeper passes `minOrderAmountOut` to
`ExecuteGroup`; `0` keeps the floor of one unit, and a negative value reverts
with DCA-004. A round that would credit an order less is treated as lacking
liquidity: `ExecuteGroup` reverts with `[GNOSWAP-ORDER-DCA-024] insufficient
output per order`, the round stays due, and a keeper may retry it once the
pools can pay more or the order leaves. The check runs in the same transaction
as the swap, against the round's actual orders, so it holds even when orders
join or leave after the keeper's quote.

An order's net payout at one fee rate grows with its `amountPerExecution`, so
the check uses the smallest order of each fee rate the round sells, the payout
formula, and that rate:

```
gross = floor(minAmountPerExecution(rate) * outputPerAmountX128 / 2^128)
floor(gross * (10,000 - rate) / 10,000) >= max(1, minOrderAmountOut)   for every rate
```

where `outputPerAmountX128` is the round's (gross) accumulator increment. An
order paid `gross` at rate `r` receives at least
`floor(gross * (10,000 - r) / 10,000)` whatever it was paid before, because its
fee is charged on its cumulative gross output (see
`pdca.CalculateMinNetAmountOut`). So the check holds for every order of the
round exactly: a feeless order is not held to the rate of another order, and an
order that pays a fee is not excused by a larger feeless one. With a positive
rate an order needs at least two gross units per round.
The proxy store indexes each group's orders by `executionFeeRate`, then
`amountPerExecution`, in `orderAmountsByGroup`. `CreateOrder` adds the entry,
and cancellation or completion removes it; a round removes the entries of
finished but unclaimed orders it passes, as they no longer sell. A round reads
the first selling entry of each fee rate, one seek per rate in the index.

`GetExecutionQuote` reports the same orders the round checks:

- `minAmountsByExecutionFeeRate`: by ascending rate, each fee rate's
  `executionFeeRate` and its smallest selling order `minAmountPerExecution`.
- `expectedMinOrderAmountOut`: the least output, net of its own rate, any of
  those orders would be credited at `expectedAmountOut`: the value the round
  compares with `max(1, minOrderAmountOut)`.
- `minAmountPerExecution`: the smallest selling order of any rate.

All are `0` or empty when the group has no input. A keeper can skip a round whose
`expectedMinOrderAmountOut` is below its minimum.
One small order holds back the whole group's rounds, larger orders included,
until it is cancelled, force-cancelled, or the price moves. The
`POOL_MANAGER` sets a per-token minimum from an oracle price so new
orders are worth a set value per round whatever the token's decimals. A keeper
may close a blocking order with `ForceCancelOrder`, which pays the owner as
`CancelOrder` would.

The independent DCA pool list is owned by
[`gno.land/r/gnoswap/order/whitelist`](../contracts/r/gnoswap/order/whitelist/state.gno),
not by the DCA proxy. It is separate from the Limit list. The realm exposes
these calls; write calls include `cur realm` and callers pass `cross(cur)`:

```go
AddWhitelistedPool(cur realm, target, poolPath string)
RemoveWhitelistedPool(cur realm, target, poolPath string)
IsWhitelistedPool(target, poolPath string) bool
GetWhitelistedPools(target string) *rotree.ReadOnlyTree
HasWhitelistedPool(target, tokenIn, tokenOut string) bool
```

Pass `"dca"` (`whitelist.TargetDCA`) as `target` for DCA. The whitelist starts
empty; adding an existing pool path (`token0:token1:fee`) explicitly enables it
for that target. No prior DCA proxy-owned pool list is implicitly migrated.
`GetWhitelistedPools` returns that target's read-only `poolPath -> true` tree;
`HasWhitelistedPool` reports whether an existing direct pool for the pair is
allowed.

Admin or governance may add or remove pools. Other callers need
`PoolManagerRole` (role 3, label `POOL_MANAGER`) assigned to the
`AddWhitelistedPool` and `RemoveWhitelistedPool` selectors on the whitelist
realm path `gno.land/r/gnoswap/order/whitelist`, rather than on the DCA path.
Updates emit `OrderWhitelistedPoolUpdated` with the `target` attribute.

Removing a pool does not affect order cancellation, claims, or refunds. DCA
execution selects from the remaining whitelisted direct pools, and fails when
none can fill the round. `GetExecutableGroups` does not check the whitelist, so
it can list a group with no currently eligible pool.

## Manager Settings

`PoolManagerRole` (role 3, label `POOL_MANAGER`; admin and governance too)
manages both DCA and Limit pool whitelists, plus DCA's pool policies: per-token
minimum order sizes and directional pair price limits. It is intentionally one
shared management role; separate DCA and Limit managers are not required.
Pool-list selectors are assigned on the whitelist realm, while token-minimum and
pair-price-limit selectors are assigned on the DCA realm. This role alone does
not grant DCA round execution, force cancellation, or Limit order execution.

`SetTokenMinAmountPerExecution(tokenPath, amount)` sets the minimum input per
execution of new orders selling a registered token, in raw units; `0` removes
it. `CreateOrder` applies the larger of it and the global
`Config.MinAmountPerExecution()`, so a token minimum cannot lower the global
one. Existing orders are unaffected. Changes emit
`DCATokenMinAmountPerExecutionUpdated`.

`SetPairPriceLimit(inputToken, outputToken, minOutputPerInputX128)` sets, per
direction, the least pool output (raw `outputToken` units before the execution
fee) per raw unit of input, in Q128 as a decimal string; `"0"` removes it.
Every quote and round of the direction converts it into the pool swap's
`sqrtPriceLimitX96`, after the pool's fee tier, rounded so it never loosens:

```text
selling token0: P >= L / (1 - fee)      selling token1: P <= (1 - fee) / L
```

where `P` is the pool price (token1 per token0) and `L` the limit, clamped into
the pool's accepted range. Each unit of input then fills at a marginal rate of
at least `L`, whatever `amountOutMin` the keeper passes, and the swap crosses
only the ticks up to the limit.

The limit derives from an oracle price, not from each pool's price, so a pool
whose price sits far on the favorable side of its limit (an empty pool, or one
pushed past its liquidity) would walk every tick in between. Such a pool is
ineligible without a quote when its price is more than
`Config.MaxPoolPriceDeviationRate` basis points of price past its limit
(`pool price deviates too far from the pair price limit`). Together with the
limit itself this bounds the gas of quotes and rounds. Admin or governance sets
the rate with `SetMaxPoolPriceDeviationRate` (0 to 10,000); v0 starts at 2,000
(20%), and 0 disables the check. A
direction without a limit cannot be quoted, executed, or receive new orders;
removing a limit stops its existing groups until one is set again, while owners
can still cancel. A changed limit applies to the next quote or round, existing
orders included. Changes emit `DCAPairPriceLimitUpdated`.

Each limit stores its update time. A limit set more than
`Config.MaxPairPriceLimitAge` seconds ago makes every pool of its direction
ineligible without a quote (code `price_limit_stale`,
`pair price limit is older than its maximum age`): if the manager stops
refreshing limits, rounds wait instead of trading at a stale oracle price.
Owners can still claim and cancel. Admin or governance sets the age with
`SetMaxPairPriceLimitAge` (60 to 604,800 seconds); v0 starts at 3,600 (one
hour), and the check cannot be turned off. The manager must refresh each traded
direction within that age, even when the price has not moved.

## Accounting, Claims, and Cancellation

After the pool swap, the whole output updates the group's Q128 accumulator by
`floor(swapAmountOut * 2^128 / roundInput)`. Each order's debt starts at the
accumulator value when it joins, so it earns nothing from earlier rounds. Its
accrued gross output is `floor(amountPerExecution * (endAccumulator - debt) /
2^128)`. Each payout deducts the order's execution fee from it (see
[Execution Fees and Payout](#execution-fees-and-payout)). A claim of an active
order advances the debt only by the accumulator share its gross output pays
for, `ceil(gross * 2^128 / amountPerExecution)`, so the remainder below one
output unit stays owed and is paid once later rounds add it up to a whole
unit. An end-round snapshot lets the order settle against the accumulator at
its own final round, even if its group continues; the remainder left when the
order completes or is cancelled stays in escrow as dust. `GetClaimableAmount`
reports what the next claim pays the owner, net of the fee;
`Order.ClaimedAmount` is the lifetime net output paid and
`Order.ExecutionFeeAmount` the lifetime fee.

`Claim` is permissionless, but transfers accrued output only to the order owner.
It releases logs whose complete round ranges have executed. A zero-value claim
before the final round does not advance payout state or emit an order-claimed
event. Once the final round executes, claiming finalizes the order: its
remaining logs and indexes are released/deleted, and the active order record is
removed. `GetOrder` only returns active orders; final outcomes are represented
by events, not retained order records.

`CancelOrder` is owner-only. It pays accrued output, refunds `amountPerExecution
* (endRound - group.Round())` for unexecuted rounds, removes the order's amount
from future rounds, releases its remaining logs, and deletes the active record.
If all rounds already executed, cancellation instead completes the order: it
pays accrued output and refunds no input.

`ForceCancelOrder` is keeper-only (`DCA_ORDER_KEEPER` at deployment) and closes
an active order that blocks its group's rounds exactly as `CancelOrder` would
for its owner: accrued output and unsold input go to the owner. The order must
have rounds left and meet one of these conditions, checked on-chain before it
leaves its group:

| `reason` | Condition |
| --- | --- |
| `below_min_amount` | `amountPerExecution` is below `GetMinAmountPerExecution(inputToken)` now |
| `no_order_output` | the next round is due and, quoted as `ExecuteGroup` would run it now, credits the order less than one output unit after its execution fee |
| `exceeds_pool_capacity` | the next round is due, no pool can fill it as quoted now while a pool fills part of it within the price limit (`partial_fill` with some output; an empty pool's partial fill of nothing does not count), and no order of the round has a larger `amountPerExecution` |

A round that needs several orders gone is shrunk one call at a time, each
taking a largest order, until it fills; the remaining orders are then healthy
again. Any other order reverts with `order does not block its group`,
including a smaller order of an over-capacity round and one whose round fails
for every order alike (no or a stale price limit, pools past it, without a
price or without liquidity, or a failed quote).
`DCAOrderForceCancelled` carries the `DCAOrderCancelled` fields and `reason`.
As with every release, the freed execution-log deposit goes to the transaction
signer; the conditions keep keepers from closing healthy orders for it.

`ClaimGroupOrders` is permissionless and pays each owner's output as `Claim`
does. It examines at most `min(maxOrderCount, maxClaimBatchSize)` active group
orders in ascending ID order after `startAfterOrderID`; `maxOrderCount` must be
positive. Its return is the number paid or completed and the last examined ID
when more remain; pass that cursor to the next call until it returns 0. Finished
orders are deleted. Log storage refunds go to the caller who releases them,
making keeper claims a storage-refund incentive, not a token payout.
`GetOrderIDsByOwner` and `GetOrderIDsByGroup` also page active orders by
ascending ID.

## Execution Fees and Payout

The DCA execution fee is a share of each order's gross output in the output
token, at the rate the order snapshotted when it was created. Admin or
governance may set the rate new orders snapshot from 0 through 1,000 bps; the
v0 initial rate is 15 bps. A rate change applies to orders created afterwards
only, never to existing orders.

The fee is charged by every payout (`Claim`, `ClaimGroupOrders`,
`CancelOrder`, `ForceCancelOrder`) on the order's cumulative gross output, so
splitting the output over many payouts never rounds the fee away:

```
paidGross = claimedAmount + executionFeeAmount
fee       = floor((paidGross + gross) * rate / 10,000) - floor(paidGross * rate / 10,000)
payout    = gross - fee
```

After every payout the order's lifetime fee equals
`floor(lifetimeGross * rate / 10,000)`. A round charges no fee, and the pool
swap no router fee.

A payout keeps the fee as pending by output-token path and never calls the
protocol-fee realm, so that realm cannot block withdrawals. Every round
approves and forwards the pending fee of its output token to the protocol-fee
realm, and `CollectPendingExecutionFee` lets anyone forward a token's pending
fee when no round of that output token runs (for example after its last
groups finish). If that collection returns an error (including while
protocol-fee collection is halted), the round or call still succeeds and the
fee stays pending. A panic in the protocol-fee realm, such as a caller check
that does not allow the DCA realm, reverts the whole round instead; deploy
against a ProtocolFee version that accepts the order realms (see the
contributor guide). `GetPendingExecutionFeeAmount` reports only this DCA
execution-fee balance.

`DCAOrderClaimed`, `DCAOrderCancelled`, and `DCAOrderForceCancelled` report the
payout's `grossAmount`, `executionFeeRate`, `executionFeeAmount`, and net
`claimedAmount`, with the order's `totalClaimedAmount` and
`totalExecutionFeeAmount`. `DCAExecutionFeeCollected` reports the fee payouts
charged (`executionFeeAmount`), and the amount a round or
`CollectPendingExecutionFee` forwarded (`forwardedAmount`) or left pending
(`pendingAmount`); `CollectPendingExecutionFee` reports an empty `groupId` and
round 0.

## Authorization, Halts, and Upgrades

`Claim` and `ClaimGroupOrders` may be called by anyone; order output always goes
to the owner. Only the owner may cancel. Only DCA keepers may execute groups and
force-cancel orders. Admin or governance controls configuration and `UpgradeImpl`.
Admin or governance, and the `POOL_MANAGER` role for its assigned
selectors, manage the shared pool whitelist, DCA token minimums, and pair price
limits. Whitelist management calls are made on the whitelist realm, not through
the DCA proxy.

The shared halt controls apply to DCA operations as follows:

| Halt operation | Blocked calls |
| --- | --- |
| `execute` | `CreateOrder`, `ExecuteGroup` |
| `withdraw` | `ExecuteGroup`, `Claim`, `CancelOrder`, `ClaimGroupOrders`, `ForceCancelOrder`, `CollectPendingExecutionFee` |

Either an execute or withdraw halt blocks rounds. Only the execute halt blocks
new orders; creation remains allowed during a withdraw-only halt. Halting the
limit-order target does not affect DCA. The same operation on the `all` target
also applies to DCA.

Order, execution, and admin configuration methods reject re-entry while a group
swap is in progress. The execution lock is stored in the proxy, and
`UpgradeImpl` also rejects an upgrade during execution.

The proxy's version manager passes each registered implementation the same
proxy-owned `IDCAOrderStore`. `impl/v0` initializes missing store trees/config
without replacing existing data. `UpgradeImpl` switches only to a registered
package path; use `GetImplementationPackagePath` to inspect the active path. The
[upgrade scenario](../tests/scenario/dca/dca_upgrade_filetest.gno) checks that
orders, groups, logs, indexes, configuration, and pending fees survive switching
implementations.

Getters return copies of stored orders, groups, and configuration, rather than
pointers that could mutate proxy state.

## Pitfalls

- Order input is escrowed up front, but output remains in the DCA realm until a
  claim or cancellation pays it to the owner.
- A whitelisted pool at creation does not guarantee enough liquidity for a later
  full-size round; DCA only uses a direct pool and cannot partially fill.
- A round must fill within the pair price limit. A limit left behind a falling
  market makes rounds revert until the manager updates it; a limit left behind a
  rising market protects less than intended.
- `amountOutMin` is a pool-output floor before any execution fee. Do not
  mistake `expectedOrderAmountOut` for the pool-output quote or subtract the
  execution fee twice.
- An order's fee rate is fixed at creation. Read it from the order
  (`ExecutionFeeRate`) or `DCAOrderCreated`, not from the current
  `GetExecutionFeeRate`, and deduct it from the accumulator-based gross output
  when computing claimable output off-chain.
- A stale keeper quote is rejected when aggregate input changes; re-quote after
  any order joins or leaves the group.
- A round reverts with DCA-024 while it would credit any of its orders less than
  `max(1, minOrderAmountOut)` output units after its own execution fee
  rate. A tiny `amountPerExecution` in a group whose output token is
  worth more per raw unit than the input holds back every order of the group.
- The execution-log storage deposit is not part of the input-token amount. Its
  refund follows the transaction that frees the log, which may be a keeper's
  group claim.

## Relevant Scenarios

- [Basic lifecycle](../tests/scenario/dca/dca_basic_lifecycle_filetest.gno)
- [Execution slots](../tests/scenario/dca/dca_execution_slot_filetest.gno)
- [Execution gap](../tests/scenario/dca/dca_timing_gap_allow_filetest.gno)
- [Late rounds](../tests/scenario/dca/dca_timing_long_delay_filetest.gno)
- [Pool selection](../tests/scenario/dca/dca_pool_selection_filetest.gno)
- [Pool whitelist](../tests/scenario/dca/dca_pool_whitelist_filetest.gno)
- [Manager settings, price limits, and force cancellation](../tests/scenario/dca/dca_manager_settings_filetest.gno)
- [Empty pools within a price limit](../tests/scenario/dca/dca_no_liquidity_filetest.gno)
- [Stale keeper
  requests](../tests/scenario/dca/dca_stale_keeper_request_filetest.gno)
- [Execution fees](../tests/scenario/dca/dca_execution_fee_filetest.gno)
- [Per-order execution fee rates](../tests/scenario/dca/dca_order_fee_snapshot_filetest.gno)
- [Minimum output per order](../tests/scenario/dca/dca_min_order_output_filetest.gno)
  and its [node revert](../tests/integration/testdata/dca_min_order_output_on_node.txtar)
- [Execution-log
  lifecycle](../tests/scenario/dca/dca_execution_log_lifecycle_filetest.gno)
- [Group-claim
  pagination](../tests/scenario/dca/dca_claim_group_orders_pagination_filetest.gno)
- [Halt matrix](../tests/scenario/dca/dca_halt_matrix_filetest.gno)
- [Upgrade round trip](../tests/scenario/dca/dca_upgrade_filetest.gno)
