# GnoSwap Order Protocol

Order contracts for [GnoSwap](https://github.com/gnoswap-labs/gnoswap) on gno.land, covering dollar-cost averaging (DCA) and limit orders.

A DCA user escrows `amountPerExecution * executionCount` of a token and the realm sells
`amountPerExecution` of it for another token through the GnoSwap router every
`interval` seconds, at a chosen slot of the interval (e.g. 09:00 UTC daily).
The pool is not fixed by the order: each round trades on the
pair's best whitelisted pool at execution time (see [Pool whitelist](#pool-whitelist)).
Rounds are executed by keepers holding the DCA keeper role; like the router's swap
fee, the execution fee is deducted from each round's swap output, and the rest of
the bought token accrues to the order and can be claimed at any time.

## Contents

- [Limit orders](#limit-orders)
- [Design](#design)
- [Public API](#public-api)
- [Project layout](#project-layout)
- [Getting started](#getting-started)
- [Testing](#testing)
- [Deployment](#deployment)

## Limit orders

Limit orders escrow a total `makingAmount` of `tokenIn` against a total `takingAmount` owner-net output target. These are order-wide amounts, distinct from each fill's positive `amountIn`. `makingAmount` must meet the current `MinMakingAmount()` (default 1 raw input-token unit). `slippageBps=0` enforces the making/taking ratio. Every order requires a positive future `expiresAt` Unix timestamp within the configured duration range; zero and negative expiry are rejected. The initial duration settings are 300 seconds and 2,592,000 seconds (30 days), not hard configuration bounds: admin or governance may set any `0 < minDuration <= maxDuration`. `CreateOrder` takes six primitive `MsgCall` arguments; pass an explicit `0` for strict-ratio `slippageBps` and a valid finite `expiresAt` (there is no `OrderOptions` object). The backend supplies each fill's `routeArr` and `quoteArr` in GnoSwap Router format: `*POOL*` joins hops within a route and commas separate routes. The Router accepts 1–7 routes with 1–3 hops each; `quoteArr` contains positive integer percentages summing to 100 (use `"100"` for one route). The Limit API has no quote endpoint; a backend can simulate directly with the Router. Creation does not require a direct pool, and the contract does not store, choose, optimize, or fall back to another route. Fill events report the supplied `routeArr` and `quoteArr`. Completed, cancelled, and cleaned-up orders are removed from both indexes; terminal history is available through events, not order getters.

The shared keeper policy restricts `ExecuteOrder` to `LIMIT_ORDER_KEEPER` by default, with no admin bypass.

Limit execution fee rates (`executionFeeRate`, default 15 bps, maximum 1,000 bps) are snapshotted per order and retain cumulative floor rounding. The charged output fee is `executionFee`; Limit has no configurable fee recipient and does not charge an additional protocol fee. It approves the GnoSwap ProtocolFee realm and calls `AddToProtocolFee`, which pulls and registers fees. If ProtocolFee is halted or that call returns an error, the fill and owner payout still succeed; the charged fee stays pending by output token. A later fill to the same token attempts to forward pending fees together with its current execution fee, even if the current fee is zero. `LimitExecutionFeeCollected.executionFeeAmount` reports the incremental charged fee alongside token-wide forwarded/pending amounts. `GetPendingExecutionFeeAmount(tokenPath)` reports pending amounts.

## Design

### Packages

| Package        | Path                                   | Role                                                                                                                                                                                                                                   |
| -------------- | -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Pure package   | `gno.land/p/gnoswap/order/dca/v0`      | Immutable domain types (`Order`, `Group`, `RoundMark`, `Config`), the proxy/implementation interfaces (`IDCAOrder`, `IDCAOrderStore`), and stateless helpers: round scheduling, Q128 accumulator math, fee math, B+tree key encodings. |
| Proxy realm    | `gno.land/r/gnoswap/order/dca`         | Permanent entry point. Owns the KV store, escrowed funds, and the upgrade switch.                                                                                                                                                      |
| Implementation | `gno.land/r/gnoswap/order/dca/impl/v0` | Business logic behind the proxy. Registers itself with the proxy at `init`.                                                                                                                                                            |
| Pure package   | `gno.land/p/gnoswap/order/limit/v0` | Limit-order types, interfaces, key encoding, and widened arithmetic. |
| Proxy realm    | `gno.land/r/gnoswap/order/limit` | Permanent limit-order entry point, custody, KV store, and upgrade switch. |
| Implementation | `gno.land/r/gnoswap/order/limit/impl/v0` | Limit-order operations, validation, configuration, queries, and events. |
| Access manager | `gno.land/p/gnoswap/order/access/manager/v0` | Pure role and permission model (port of OpenZeppelin AccessManager) used by the keeper realm.                                                                                                                                    |
| Keeper realm   | `gno.land/r/gnoswap/order/keeper`      | Keeper roles shared by the order realms (`DCA_ORDER_KEEPER`, `LIMIT_ORDER_KEEPER`, custom roles) and which role may call each selector.                                                                                                |
| Order halt     | `gno.land/r/gnoswap/order/halt`        | Shared `execute`/`withdraw` halt switches integrated by both DCA and limit-order targets. |

The proxy follows the GnoSwap upgrade pattern:

```
User / Keeper ──► r/gnoswap/order/dca (proxy, permanent)
                     │  getImplementation()
                     ▼
                  r/gnoswap/order/dca/impl/v0 (implementation)
                     │  IDCAOrderStore
                     ▼
                  KV store owned by the proxy (shared by every version)
```

Types and interfaces shared by the proxy and every implementation live in the
immutable `p/gnoswap/order/dca/v0` package, so a new implementation (e.g.
`impl/v1`) compiles against exactly the same definitions as the stored state.

`UpgradeImpl` (admin or governance) switches to another registered version.

### Group accumulator

Orders that sell the same token for the same token at the same interval and slot
share a **group** (`<inputToken>:<outputToken>:<interval>:<slotOffset>`), whatever
pool each round uses.
One round sells the sum of the
active orders' `amountPerExecution` in a single router swap, so execution cost does
not grow with the number of orders.

Each round adds `executedAmountOut * 2^128 / executedAmountIn` to the group
accumulator `accumulatedOutputPerAmountX128`, where `executedAmountIn` is the
group `orderAmount`, all of it swapped, and `executedAmountOut` is the router output
after the execution and protocol fees (see Fees).
An order joining at round `r0` stores the current accumulator as its debt and owns

```
amountPerExecution * (acc(min(round, endRound)) - debtX128) / 2^128
```

of output. When the last round of some orders executes, a per-round **mark**
snapshots the accumulator and removes their amount from the group `orderAmount`,
so finished orders are paid without per-round history.

### Lifecycle

1. **CreateOrder** – requires a whitelisted pool for the pair (see Pool whitelist),
   pulls exactly `amountPerExecution * executionCount`
   from the caller (approve `Address()` first) and joins the group. The caller
   also pays for the order's execution logs, one per three rounds (see Execution logs).
   A new or idle group runs its next round at the first slot from now
   (see Execution slots), not at creation.
2. **ExecuteGroup** – only keepers (see Keeper roles) may run a group once
   `nextExecutionTimestamp` has passed. The whole round input trades on the best
   pool (see Pool selection); the execution fee is deducted from the swap
   output (see Fees). Late execution skips missed slots and keeps the cadence,
   and the next round waits at least the execution gap. The keeper can pass an
   `amountOutMin` quoted for `expectedAmountIn`; the round reverts with `032`
   if the group `orderAmount` changed before inclusion, and the keeper quotes again.
3. **Claim** – anyone may trigger; output always goes to the owner, and the
   order's logs of executed rounds are released to the caller. A claim pays
   all accrued output in one transfer (a GRC20 total supply fits in int64), and
   the first claim after the last round executes completes the order.
4. **CancelOrder** – owner only. Pays accrued output and refunds the input of
   unexecuted rounds.
5. **ClaimGroupOrders** – keepers deliver output to owners without a `Claim`,
   in gas-bounded pages (see Keeper claims).

A completed or cancelled order is deleted, refunding its storage deposit to whoever
finalized it (see Keeper incentives). Stored orders are therefore always active and
keep only their payout state (`debtX128`, `claimedAmount`) as mutable data; the
final status, refund, and cancel round are reported in the order events.

### Error handling

Following GnoSwap (e.g. launchpad), internal functions return `error` and the
entry points (`CreateOrder`, `ExecuteGroup`, ...) panic with `err.Error()`.
`assertIs...` helpers in `assert.gno` panic directly. Panics always carry a
string with an error code such as `[GNOSWAP-ORDER-DCA-006]`.

### Safety properties

- Checks-effects-interactions: round, schedule, and next `orderAmount` are persisted
  before the router call; only the swap-dependent accumulator is written afterwards.
- An execution lock in the proxy store rejects re-entry into every state-changing
  entry point (and `UpgradeImpl`) during the swap and the execution and protocol
  fee transfers.
- Swap results are verified against the realm's actual balance deltas.
- No standing router or execution fee allowance is left on escrowed funds.
- Getters return deep copies (`Order.Clone`, `Group.Clone`, `Config.Clone`).
  A stored pointer must never leave the realm: methods of `p/` types run with the
  storing realm's authority, so a caller holding one could mutate state through
  its setters.
- Halt: DCA operations are halted by the order halt switches
  (`gno.land/r/gnoswap/order/halt`, see [Halt](#halt)), not by GnoSwap halt levels.

### Fees

The execution fee is the only fee a round charges. It is a global admin/governance
config value in basis points of `BasisPointDenominator` (`10000`), not a
per-order rate:

| Fee | Taken from | Token | Rounding | Goes to | Pending ledger | Setter (default, cap) |
| --- | --- | --- | --- | --- | --- | --- |
| Execution fee `executionFeeRate` | each round's router output (`swapAmountOut`) | output | down | `protocol_fee.AddToProtocolFee` | `pendingExecutionFees` (`GetPendingExecutionFeeAmount`) | `SetExecutionFeeRate` (15, 1000) |

It follows the router's swap fee: it is taken from the swap output, after the
swap, never from the order input. There is no creation fee: `CreateOrder`
escrows exactly the order input. At each `ExecuteGroup`:

```
executedAmountIn   = group orderAmount                                   -> router
swapAmountOut      = router output, after the router fee
executionFeeAmount  = floor(swapAmountOut * executionFeeRate / 10000)      -> protocol_fee
executedAmountOut  = swapAmountOut - executionFeeAmount                   -> orders
```

The accumulator divides `executedAmountOut` by the full `executedAmountIn`, so
orders bear the fee in proportion to their input. The rate in effect at the round
applies to every order of the group, including existing ones. `GetExecutionQuote`
reports `expectedAmountOut`, `executionFeeRate`, `expectedExecutionFeeAmount`, and
`expectedOrderAmountOut`; the round's `DCAGroupExecuted` event records
`executionFeeAmount`.

#### Execution fee

`ExecuteGroup` deducts `floor(swapAmountOut * executionFeeRate / 10000)` from each
round's router output (already net of the router fee) and credits only the rest
to the group accumulator. `executionFeeRate` is a global config value in basis
points with the router swap fee's bounds: default `15` (0.15%), at most `1000`
(10%). Admin or governance sets it with `SetExecutionFeeRate`.

The fee is taken at execution, not when orders are paid:

- every payout path (`Claim`, `ClaimGroupOrders`, `CancelOrder`) reads the same
  net accumulator, so no path can skip or double-charge the fee;
- a rate change applies to later rounds only, never to output already earned;
- one fee transfer per round instead of one per order, with rounding on the
  round total instead of per order.

The fee is forwarded in the same call with `protocol_fee.AddToProtocolFee`
(approve, then the protocol fee realm pulls it). While protocol fee collection is
halted, or if `AddToProtocolFee` returns an error, the amount is held in the
`pendingExecutionFees` store tree (`GetPendingExecutionFeeAmount(tokenPath)`) and
forwarded with the next round that collects the same token, so a halt never
blocks execution. `amountOutMin` still applies to the router output before the
execution fee; `GetExecutionQuote` reports `expectedAmountOut`,
`expectedExecutionFeeAmount`, and `expectedOrderAmountOut`.

`AddToProtocolFee` must accept the DCA realm as a caller: this repository pins
GnoSwap `test/allow-protocol-fee` (through `.env`), whose protocol fee realm
accepts any caller.

### Keeper claims

Output accrues to orders and is pulled with `Claim`.
To deliver it automatically, keepers call `ClaimGroupOrders` after rounds,
separately from `ExecuteGroup`, so execution cost stays independent of the
number of orders.

```
ClaimGroupOrders(groupID, startAfterOrderID, maxOrderCount) (claimedOrderCount, nextCursor)
```

- Pays each examined order exactly as `Claim` would; output always goes to the
  owner. Orders whose last round ran and are fully paid complete and are deleted.
- Releases each examined order's logs of executed rounds (see Execution logs).
- Examines at most `min(maxOrderCount, maxClaimBatchSize)` active orders after
  `startAfterOrderID`, in ID order. Orders with nothing to pay still count,
  so the page size bounds the gas.
- Repeat with the returned cursor until it is 0. New orders get higher IDs and
  finished orders leave the group's order index, so orders added or cancelled
  between pages are neither skipped nor paid twice.
- Claiming every round leaves up to one unit of rounding dust per order and
  payout in the escrow (one final claim leaves at most one per order).

Gas measured on the txtar node before execution logs were added:

| Orders in the page | `ClaimGroupOrders` gas |
| --- | --- |
| 1 | 32.0M |
| 10 | 59.2M |
| 20 | 91.7M |

That is about 26.7M fixed plus 3.25M per order. The default `maxClaimBatchSize` of
50 keeps a page near 190M gas; it is admin-adjustable up to 500.
`ExecuteGroup` gas does not grow with orders (109.5M with 1 order, 112.9M with 30).

### Execution logs

Each order has one `ExecutionLog` per three consecutive rounds
(`pdca.ExecutionLogRoundCount`): its rounds `[firstRound, lastRound]` and the
input the order sells in each (`amountIn`, its `amountPerExecution`). The logs
live outside the order, in the realm's `executionLogs` tree, which stores only
the last round inline in its leaf:

```
executionLogs: ExecutionLogKey(orderID, firstRound) -> lastRound
```

A tree entry costs about 640 bytes of storage whatever it holds, so covering
three rounds keeps the deposit near 0.02 GNOT per round. Their storage deposit
rewards whoever delivers the rounds. The rounds' swap results are in the
`DCAGroupExecuted` events, and accounting uses the group accumulator.

| Operation | Who | Work |
| --- | --- | --- |
| store one log per three rounds | `CreateOrder` (owner pays the deposit) | `ceil(executionCount / 3)` tree entries |
| nothing | `ExecuteGroup` | O(1), independent of orders |
| remove the order's logs whose rounds all executed | `Claim`, `ClaimGroupOrders` | one removal per released log |
| remove every log of a finished order | `Claim` / `ClaimGroupOrders` completing it, `CancelOrder` | one removal per remaining log |

A log stays until every one of its rounds executed, so a claim one or two rounds
into a log releases nothing. The deposit is refunded to the transaction signer:
a fixed amount per log, so the reward grows with the orders and rounds a keeper
delivers. `GetExecutionLogs(orderID, count)` returns the unreleased logs, and
`GetOrder(orderID).ExecutionLogCount()` their number.

### Keeper incentives

Keepers earn the storage deposit of the logs and orders they release; a round
charges no fee for its executor.

**Execution logs.** The logs released by `Claim` or `ClaimGroupOrders` refund
their storage deposit to the caller, so every three delivered rounds of an
order pay the keeper a fixed refund, whether or not the order finished.

**Storage refunds.** A finished order (completed or cancelled) is deleted:
its record, owner and group index entries, and its end-round mark once no order
references it. gno.land refunds the storage deposit of freed bytes to the
transaction signer, so whoever finalizes an order collects its deposit:
the keeper through `ClaimGroupOrders`, or the owner through `Claim` /
`CancelOrder`. The final order state is kept in the `DCAOrderClaimed` /
`DCAOrderCancelled` event, not in state; `GetOrder` returns an error afterwards
and the owner and group listings show active orders only.

Measured on the txtar node (100 ugnot/byte storage price, 1 ugnot/1000 gas floor):

| Call | Gas | Storage | Keeper net |
| --- | --- | --- | --- |
| `CreateOrder` (1 execution, joins a group, paid by the user) | 46M | +4.7 KB | — |
| `ExecuteGroup` (first round of the pair) | 114M | +7.3 KB, mostly first-touch token and protocol-fee ledgers | cost |
| `ClaimGroupOrders` finishing 10 orders (`dca_claim_group_orders_refund.txtar`) | 69M | −62.1 KB, refund 6,210,100 ugnot | +3,210,100 ugnot after paying 3,000,000 ugnot for the full 3B gas-wanted |

Logs make `CreateOrder` cost grow with the order's rounds. Measured in a filetest
(100 ugnot/byte): about 214 B (0.021 GNOT) and 55k gas per round for a
1,000-round order, which stores 334 logs (~0.21 MB) and costs about 84M gas to
cancel; an order of 1 to 3 rounds stores one log of about 640 B (0.064 GNOT).
At the default maximum of 1,000 rounds every path stays far below the 3B block
gas limit. Every order pays for its own logs, even when it shares rounds with
others. Releasing removes one tree entry per log, so a `ClaimGroupOrders` page
costs more gas the longer its orders went unclaimed.
Refunds go to the signer only while `ugnot` is not a restricted denom; with
`bank.restricted_denoms=["ugnot"]` the chain sends them to the storage fee collector.

### Pool selection

Each round picks one direct pool of the pair at execution time:

1. **Candidates**: the whitelisted pools of the pair, one per fee tier, by fee
   (see Pool whitelist).
2. **Ranking**: the pool whose `DrySwap` of the full round amount
   returns the most output, consuming all input. Ties keep the lower fee tier.

The quote ranks because it already reflects fee, depth, and the round's price
impact. Lowest fee or deepest liquidity alone can pick a worse execution.
If no pool can fill the round, it reverts with `026` and each pool's reason;
a pair with no whitelisted pool has no candidates and reverts with `026` too.
The pool used is recorded in `DCAGroupExecuted` (`poolPath`).

Keepers call `GetExecutionQuote(groupID)`, which evaluates every candidate the
same way, to get the selected pool and `expectedAmountOut` for the whole round
input, after the router fee and before the execution and protocol fees.
Pass `amountIn` as `expectedAmountIn` and derive `amountOutMin` from
`expectedAmountOut`. A floor is never rescaled: one quoted for a larger input
keeps that trade's price impact, which is too loose for a smaller round.

Gas: `ExecuteGroup` quotes only when the pair has two or more pools;
a single pool is used directly and the router reverts if it cannot
absorb the full input. Measured on the txtar node:

| Pools for the pair | `ExecuteGroup` gas |
| --- | --- |
| 1 (fixed pool, before this design) | 108.1M |
| 1 | 109.5M (+1.3%, candidate discovery) |
| 2 | 134.4M (+23%, one `DrySwap` per pool) |

Only direct pools are used; multi-hop routes are out of scope.
A round trades on a single pool; it is not split across pools.

### Pool whitelist

Rounds trade only on whitelisted pools. The whitelist lives in the proxy
store (`whitelistedPools`: `poolPath -> true`) and starts empty at deployment,
so pools must be whitelisted before the first order.

- `AddWhitelistedPool(poolPath)` whitelists an existing GnoSwap pool
  (`token0:token1:fee`); `RemoveWhitelistedPool(poolPath)` removes one.
  Adding a missing or already whitelisted pool, or removing one that is not
  whitelisted, fails with `033`.
- Callers: admin or governance, or accounts holding the role
  `gno.land/r/gnoswap/order/keeper` assigns to the `AddWhitelistedPool` /
  `RemoveWhitelistedPool` selectors on the DCA target (`DCA_ORDER_KEEPER` at
  deployment). Others fail with `025`.
- `CreateOrder` requires at least one whitelisted pool connecting the pair
  (`001` otherwise).
- Pool selection and `GetExecutionQuote` consider only the pair's whitelisted
  pools. Removing a pool does not touch existing orders: their rounds keep
  trading on the pair's other whitelisted pools, and revert with `026` while the
  pair has none, until a pool is whitelisted again. `GetExecutableGroups` does
  not check the whitelist.
- Getters: `IsWhitelistedPool(poolPath)`, `GetWhitelistedPools(offset, count)`
  (key order). Changes emit `DCAWhitelistedPoolUpdated`.

### Execution gap

A group's next round is at least `minExecutionGapRate` (basis points of the
interval, default `5000`, half an interval) after the previous one, keeping the
slot cadence: a late round skips the slots that fall inside the gap, so it is not
followed right away by the next one. The next round still lands on the group's
execution slot (see Execution slots). Admin or governance sets it with
`SetMinExecutionGapRate` (`0` keeps the plain cadence).

### No TWAP price guard

Rounds are not gated by a TWAP price guard. The executed amount is enforced by
the best-quote pool selection and the keeper's `amountOutMin`, quoted for the
round's input; a TWAP guard would add an oracle dependency and fail-closed
downtime when a pool's observation history is short, without improving the
executed amount.

### Keeper roles

`gno.land/r/gnoswap/order/keeper` owns a `manager.State`
(`gno.land/p/gnoswap/order/access/manager/v0`) shared by the order realms.
Each realm function is a target (the realm package path) and a selector,
assigned the role allowed to call it, or `PublicRole` for anyone.

- Roles registered at deployment: `DCA_ORDER_KEEPER` (1) and
  `LIMIT_ORDER_KEEPER` (2). Core Limit fills do not consult keeper roles.
  Admin or governance adds custom roles with `AddRole(label)`, which returns
  the new role id.
- Administration uses the GnoSwap admin or governance
  (`gno.land/r/gnoswap/access`); the manager's `AdminRole` is never granted.
- Admin or governance calls `GrantRole`, `RevokeRole`, `SetRoleGrantDelay`,
  `SetTargetFunctionRole(s)`, `SetTargetClosed`, and `SetRoleLabel`; members can
  `RenounceRole`.
- DCA's `ExecuteGroup`, `AddWhitelistedPool`, and `RemoveWhitelistedPool`
  selectors are assigned to `DCA_ORDER_KEEPER` at deployment, so only granted
  keepers run rounds and manage the pool whitelist (admin and governance may
  always manage it). A public round could be
  sandwiched in one transaction, since the executor sets `amountOutMin`.
  Grant the role to keeper addresses:

```
keeper.GrantRole(1, <keeper address>)
```

  Admin or governance can move the selector to a custom role, or to
  `PublicRole`, with `SetTargetFunctionRole`.

- The caller checked is the immediate caller of `ExecuteGroup`: the signer for a
  direct `MsgCall`, or the calling realm's address when a realm relays the call.
  Unauthorized calls fail with `025`.
- Limit's `ExecuteOrder` selector requires `LIMIT_ORDER_KEEPER` at deployment.
  No members are granted automatically, including admin or governance. Grant
  role 2 to execution callers, or configure a custom role or `PublicRole`.
  Authorization checks the immediate caller against the permanent proxy target;
  a privileged origin signer does not authorize an unprivileged intermediary
  realm. Unauthorized fills fail with `GNOSWAP-ORDER-LIMIT-026`.
  Closing the target overrides even `PublicRole`. Owner cancellation and public
  expiry cleanup do not require a keeper role.
- Getters: `IsAuthorized`, `HasRole`, `GetRoleMemberSince`, `GetRoleGrantDelay`,
  `GetRoleLabel`, `GetRolesJSON`, `GetTargetFunctionRole`, `IsTargetClosed`.

### Halt

The halt realm maintains switches independent of GnoSwap's halt levels. DCA
consults the `dca` target; the Core Limit execution path does not consult the
`limit` target. Each target has an `execute` and a `withdraw` switch.

- Targets: `dca` and `limit` are registered at deployment; admin or
  governance adds more with `AddTarget(target)` (e.g. `keeper`).
  `GetTargets()` lists them.
- `SetHalted(target, operation, halted)` (admin or governance) turns a switch
  on or off for one target, or for every target with `target` = `all`.
- An operation is halted for a realm when its own target or `all` is on.

| Operation | Blocks in DCA | Blocks in limit |
| --- | --- | --- |
| `execute` | `CreateOrder`, `ExecuteGroup` | `CreateOrder`, `ExecuteOrder` |
| `withdraw` | `Claim`, `CancelOrder`, `ClaimGroupOrders` | `ExecuteOrder`, `CancelOrder`, `CleanupExpiredOrders` |

An `execute` halt stops rounds, so `CreateOrder` is rejected too: a new order
only joins rounds. A `withdraw` halt leaves rounds running, and their output
waits in escrow until withdrawals resume. While rounds are halted,
`GetExecutableGroups` lists nothing and `GetExecutionQuote` reports
`"executable":false`.
In Limit, an `execute` halt stops new orders and execution, while cancellation
and refunds remain available. A `withdraw` halt stops payouts and execution
but does not stop order creation. Reads, configuration, and implementation
upgrades remain available.
The switches are reported by `halt.IsHalted(target, operation)` and
`halt.GetHaltedJSON(target)`; halted calls fail with `GNOSWAP-ORDER-DCA-031`
or `GNOSWAP-ORDER-LIMIT-027`.

The order halt is separate from GnoSwap's protocol fee halt: while GnoSwap halts
protocol fee collection, rounds still run and the protocol fee waits in
`pendingProtocolFees` (see Protocol fee); while the order halt stops rounds, no
protocol fee is taken at all.

## Public API

All entry points live on the proxy `gno.land/r/gnoswap/order/dca`.

| Function | Caller | Description |
| --- | --- | --- |
| `CreateOrder(inputToken, outputToken, interval, slotOffset, amountPerExecution, executionCount) uint64` | anyone | Create an order; escrows exactly its input. |
| `ExecuteGroup(groupID, expectedAmountIn, amountOutMin) (int64, int64)` | anyone | Run the next round of a due group; returns the input and the output credited to orders. |
| `Claim(orderID) int64` | anyone | Pay accrued output to the order owner and release the order's executed logs. |
| `CancelOrder(orderID) (int64, int64)` | owner | Pay accrued output, refund unsold input, close. |
| `ClaimGroupOrders(groupID, startAfterOrderID, maxOrderCount) (int, uint64)` | anyone | Pay a page of a group's orders; returns the claimed order count and next cursor. |
| `SetExecutionFeeRate(executionFeeRate)` | admin / governance | Set the execution fee rate in basis points (default 15, max 1000). |
| `AddAllowedInterval(interval)` / `RemoveAllowedInterval(interval)` | admin / governance | Manage the intervals new orders may use. |
| `SetOrderLimits(minAmountPerExecution, maxExecutionCount)` | admin / governance | Order size limits (default 1 and 1,000 rounds; at most 10,000 rounds, so a cancel fits in one block). |
| `SetMinExecutionGapRate(minExecutionGapRate)` | admin / governance | Minimum gap between a group's rounds, in bps of its interval (max 10000). |
| `SetMaxClaimBatchSize(maxClaimBatchSize)` | admin / governance | Cap the orders one `ClaimGroupOrders` call examines (default 50, max 500). |
| `SetSlotStep(interval, slotStep)` | admin / governance | Set the spacing of the slot offsets new orders may use at an interval. |
| `AddWhitelistedPool(poolPath)` / `RemoveWhitelistedPool(poolPath)` | admin / governance / DCA keeper | Manage the pools rounds may trade on. |
| `UpgradeImpl(packagePath)` | admin / governance | Switch implementation version. |

Read-only getters return copies of stored state:
`GetOrder(orderID) (*Order, error)`, `GetGroup(groupID) (*Group, error)`,
`GetConfig() *Config`, `GetClaimableAmount(orderID) int64`,
`GetGroupIDs(offset, count) []string`,
`GetExecutableGroups(cursor, count) ([]*Group, error)`,
`GetOrderIDsByOwner(owner, startAfterID, count) []uint64`,
`GetOrderIDsByGroup(groupID, startAfterID, count) []uint64`,
`GetExecutionLogs(orderID, count) ([]*ExecutionLog, error)`,
`GetPendingExecutionFeeAmount(tokenPath) int64`,
`GetExecutionQuote(groupID) string` (JSON, 64-bit integers as strings),
`IsWhitelistedPool(poolPath) bool`, `GetWhitelistedPools(offset, count) []string`,
`GetImplementationPackagePath`, `Address`.
`GetExecutableGroups` pages with the cursor
`pdca.FormatScheduleCursor(group.NextExecutionTimestamp(), group.ID())` of the
last returned group.
The settings are read from the `GetConfig()` copy:
`ExecutionFeeRate()`, `MinAmountPerExecution()`,
`MaxExecutionCount()`, `AllowedIntervals()`, `MinExecutionGapRate()`, and
`MaxClaimBatchSize()`.
The admin entry points form `pdca.IDCAOrderAdmin`.

Allowed intervals are admin-managed (`AddAllowedInterval`,
`RemoveAllowedInterval`, one minute to one year). The defaults are `60` (minute),
`3600` (hour), `86400` (day), `604800` (week), and `2592000` (30 days).
Removing an interval only blocks new orders; existing orders and groups of that
interval keep running. At least one interval must stay allowed.

#### Execution slots

A group's rounds run at the unix times `t` with `t % interval == slotOffset`:
`slotOffset` is the number of seconds after each interval boundary of the unix
epoch. It must be a multiple of `GetConfig().SlotStep(interval)` in
`[0, interval)`; every slot is its own group.

| Interval | Slot step | Slots | `slotOffset` |
| --- | --- | --- | --- |
| minute, hour | the interval | 1 | `0` (on the minute / hour) |
| day | hour | 24 | `h * 3600` for `h:00` UTC |
| week | day | 7 | `d * 86400`, counting days from Thursday 00:00 UTC (1970-01-01 was a Thursday): Monday is `4 * 86400` |
| 30 days | day | 30 | `d * 86400`, day `d` of the 30-day cycle counted from the unix epoch (not a calendar date) |

Finer minute or hourly slots would split each pair's liquidity into more,
smaller rounds. The default steps bound a pair to 63 groups.

`SetSlotStep(interval, slotStep)` (admin or governance) changes a step; it must
divide the interval. Only new orders are checked: existing groups keep their slot
even when the new step no longer allows it.

Events: `DCAGroupCreated`, `DCAOrderCreated`, `DCAGroupExecuted`, `DCAOrderClaimed`,
`DCAOrderCancelled`, `DCAGroupOrdersClaimed`, `DCAExecutionFeeCollected`,
`DCAExecutionFeeRateChanged`, `DCASlotStepChanged`, `DCAExecutionLogsReleased`, `DCAConfigUpdated`,
`DCAAllowedIntervalUpdated`, `DCAWhitelistedPoolUpdated` (the keeper realm emits
`RoleLabel`, `RoleGranted`, `RoleRevoked`, `RoleGrantDelayChanged`, `TargetClosed`,
`TargetFunctionRoleUpdated`; `order/halt` emits `OrderHaltUpdated` and
`OrderHaltTargetAdded`). Events carry the accumulator state so indexers can
compute claimable amounts without state queries.

<details>
<summary>Error codes</summary>

| Code                    | Meaning                                                      |
| ----------------------- | ------------------------------------------------------------ |
| `GNOSWAP-ORDER-DCA-000` | spoofed realm on a store write                               |
| `001` / `002`           | no whitelisted pool connects the pair / inputToken equals outputToken |
| `003` / `028`           | interval not allowed / slot offset not allowed               |
| `004` / `005`           | invalid amount / number of executions                        |
| `006` / `008`           | order not found / caller is not the owner                    |
| `009` / `010`           | group not found / group not executable yet                   |
| `011`                   | swap result mismatch                                         |
| `012`                   | invalid config                                               |
| `015` / `016`           | invalid accounting state / overflow                          |
| `017` / `021`           | re-entrant call / upgrade during execution                   |
| `020`                   | invalid cursor                                               |
| `025`                   | caller is not an authorized keeper                           |
| `026`                   | no pool can fill the round                                   |
| `027`                   | execution fee rate outside [0, 1000]                          |
| `029`                   | slot step is not a positive divisor of the interval          |
| `030`                   | nil initializer passed to `RegisterInitializer`              |
| `031`                   | operation halted                                             |
| `032`                   | round input differs from the quoted `expectedAmountIn`       |
| `033`                   | pool missing, already whitelisted, or not whitelisted        |

</details>

## Project layout

```
.
├── contracts/
│   ├── p/gnoswap/order/
│   │   ├── dca/v0/                 # types, interfaces, pure helpers + unit tests
│   │   ├── limit/v0/               # limit-order types, interfaces, pure helpers + unit tests
│   │   └── access/manager/v0/      # role and permission model + unit tests
│   └── r/gnoswap/order/
│       ├── dca/                    # proxy realm + unit tests
│       │   └── impl/v0/            # implementation + unit tests (mock store)
│       ├── limit/                  # permanent limit-order proxy + unit tests
│       │   └── impl/v0/            # implementation + unit tests
│       ├── halt/                   # halt switches shared by order realms + unit tests
│       └── keeper/                 # keeper roles shared by order realms + unit tests
├── tests/
│   ├── scenario/dca/               # end-to-end filetests (*_filetest.gno)
│   ├── scenario/limit/             # standalone limit-order filetests (limit_*_filetest.gno)
│   └── integration/testdata/       # DCA and limit-order txtar lifecycle tests
├── .github/
│   ├── workflows/ci.yml            # CI: tests on PRs and pushes, format check on main
│   └── actions/toolchain/          # restores the cached toolchain, then init + setup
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

The DCA realm imports GnoSwap realms (`pool`, `router`, `access`, `common`,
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

The `Makefile` also reads a git-ignored `.env`, so a local pin persists without
editing it. The execution fee path needs a GnoSwap whose `AddToProtocolFee`
accepts the DCA realm (see Execution fee):

```sh
echo 'GNOSWAP_VERSION=test/allow-protocol-fee' > .env
make init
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
| `make test-pkg PKG=gno.land/r/gnoswap/order/dca/impl/v0 RUN=TestSetOrderLimits` | one package, optional test filter                            |
| `make test-scenario`                                                            | filetests in `tests/scenario/dca` (`RUN=<file regex>`) |
| `make update-scenario`                                                          | rewrite filetest golden output (review the diff)             |
| `make test-integration`                                                         | all txtar tests, in parallel                                 |
| `make test-integration TEST=dca_order_lifecycle`                                | one txtar test                                               |
| `make test-integration TEST=order_limit_lifecycle` | limit-order lifecycle on an in-process node |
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
make test-pkg PKG=gno.land/r/gnoswap/order/dca/impl/v0 RUN=TestSetMinExecutionGapRate EVENTS=1
make test-integration TEST=order_dca_lifecycle   # full node log
make clean-logs
```

### Unit tests

- `contracts/p/gnoswap/order/dca/v0`: domain types, order execution logs, scheduling,
  accumulator, fee, payout, and key encoding math.
- `contracts/r/gnoswap/order/dca`: the store (including spoofed-realm rejection)
  and the uninitialized-proxy guard.
- `contracts/r/gnoswap/order/dca/impl/v0`: implementation logic over an in-memory mock
  store (`_mock_test.gno`), admin guards, and payout helpers. Admin-guarded
  methods are called through small crossing helpers so `testing.SetRealm` controls
  the caller exactly as the proxy would.
- `contracts/p/gnoswap/order/access/manager/v0`: roles, grant delays, target
  function roles, closed targets, and authorization.
- `contracts/r/gnoswap/order/keeper`: deployment roles, custom roles,
  admin-only management, and call authorization.
- `contracts/r/gnoswap/order/halt`: default and added targets, switch
  authorization, target and operation validation, and how `all` and
  per-target switches combine.

### Scenario tests

`tests/scenario/dca/*_filetest.gno` run the full GnoSwap stack in the GnoVM test
runner: pool creation, liquidity, orders, keeper execution, halts, fees, and
multi-user claims. Assertions panic on failure and the `// Output:` block pins
the printed scenario.

| File                                     | Covers                                               |
| ---------------------------------------- | ---------------------------------------------------- |
| `dca_basic_lifecycle_filetest.gno`       | create, scheduled execution, partial and final claim |
| `dca_cancel_fee_validation_filetest.gno` | cancel/refund, exact escrow of the order input, admin-only limits, validation errors |
| `dca_halt_filetest.gno`                  | `order/halt` execute and withdraw switches for DCA, another target, and every target; adding targets |
| `dca_allowed_interval_filetest.gno` | removing an interval blocks new orders but keeps existing ones running; added intervals open new groups |
| `dca_claim_group_orders_filetest.gno` | paged `ClaimGroupOrders`, per-order execution log release, cancel/join between pages, `maxClaimBatchSize` cap, completion and index cleanup, dust bound |
| `dca_execution_fee_filetest.gno` | `SetExecutionFeeRate` access and bounds, fee deduction and forwarding, pending fee while halted |
| `dca_pool_selection_filetest.gno` | best quote wins over lowest fee, quote matches execution |
| `dca_execution_gap_filetest.gno` | minimum gap after a late round, admin-only setter, zero gap keeps the cadence |
| `dca_keeper_filetest.gno` | `ExecuteGroup` restricted to DCA keepers from deployment, custom roles, revocation, public again |
| `dca_multi_user_filetest.gno`            | multiple orders sharing a group, pro-rata output     |
| `dca_execution_slot_filetest.gno` | slot validation, one group per slot, first round waits for its slot, late keepers keep the slot, weekly slot weekday, `SetSlotStep` access and effect |

### Integration tests (txtar)

`tests/integration/testdata/*.txtar` start an in-process gno.land node with the
GnoSwap stack and the DCA packages loaded at genesis, then drive it with real
`gnokey` transactions. Files are linked into
`tmp/gno/gno.land/pkg/integration/testdata` as `order_<name>.txtar`.

`dca_lifecycle.txtar` exercises keeper roles with real signed transactions.

`dca_claim_group_orders_refund.txtar` checks the keeper incentive: claiming ten
finished orders refunds more storage deposit than the keeper pays in fees.
`dca_lifecycle.txtar` checks that a claim one round into a three-round log pays
the owner but releases no log, and the admin-only execution gap guard.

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
`g1t2am5k2200zr0nyqnc2hc6hd0ye50l52pngam3`.

To add a test, drop a new `.txtar` file into `tests/integration/testdata` and run
`make test-integration TEST=order_<name>`.

## Deployment

Deploy in dependency order; the GnoSwap stack must already exist on the target chain.

1. `gno.land/p/gnoswap/order/access/manager/v0`
2. `gno.land/r/gnoswap/order/keeper`
3. `gno.land/r/gnoswap/order/halt`
4. `gno.land/p/gnoswap/order/dca/v0`
5. `gno.land/r/gnoswap/order/dca`
6. `gno.land/r/gnoswap/order/dca/impl/v0` (its `init` registers and activates the implementation)

After deployment, confirm with
`GetImplementationPackagePath()` → `gno.land/r/gnoswap/order/dca/impl/v0`, then
optionally configure fees, order limits, allowed intervals, slot steps, and the
execution gap with the admin key. Defaults: execution fee 15 bps (the router's
default swap fee), minimum 1 unit per round, at most 1,000 rounds, the
five default intervals
with hourly slots for daily and daily slots for weekly and 30-day orders, and at
most 50 orders per `ClaimGroupOrders` page.

Keepers poll `GetExecutableGroups(cursor, count)` and call `ExecuteGroup` for each
due group.
