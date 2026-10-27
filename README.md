# GnoSwap Order Protocol

Order contracts for [GnoSwap](https://github.com/gnoswap-labs/gnoswap) on gno.land, covering dollar-cost averaging (DCA) and limit orders.

A DCA user escrows `amountPerExecution * executionCount` of a token and the realm sells
`amountPerExecution` of it for another token through the GnoSwap router every
`interval` seconds. The pool is not fixed by the order: each round trades on the
pair's best pool at execution time.
Rounds are executed by permissionless keepers, who earn an execution fee from each
round's input; a protocol fee is deducted from each round's output, and the rest of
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

Limit orders escrow input for a token pair and owner-net minimum. The backend supplies each fill's `routeArr` and `quoteArr` in GnoSwap Router format: `*POOL*` joins hops within a route and commas separate routes. The Router accepts 1–7 routes with 1–3 hops each; `quoteArr` contains positive integer percentages summing to 100 (use `"100"` for one route). The Limit API has no quote endpoint; a backend can simulate directly with the Router. Creation does not require a direct pool, and the contract does not store, choose, optimize, or fall back to another route. Fill events report the supplied `routeArr` and `quoteArr`. The shared keeper policy restricts `ExecuteOrder` to `LIMIT_ORDER_KEEPER` by default, with no admin bypass. See the [limit-order reference](docs/limit-order.md) for lifecycle, pricing, API, errors, and test coverage.

Limit execution fee rates (default 50 bps) are snapshotted per order and retain cumulative floor rounding. Limit has no configurable fee recipient: it approves the GnoSwap ProtocolFee realm and calls `AddToProtocolFee`, which pulls and registers fees. If ProtocolFee is halted or that call returns an error, the fill and owner payout still succeed; the charged fee stays pending by output token. A later fill to the same token forwards pending fees together with its current fee on a successful ProtocolFee call, even when that fee is zero. `GetPendingProtocolFeeAmount(tokenPath)` reports pending amounts; see the [limit-order reference](docs/limit-order.md) for settlement details.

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

Orders that sell the same token for the same token at the same interval share a
**group** (`<inputToken>:<outputToken>:<interval>`), whatever pool each round uses.
One round sells the sum of the
active orders' `amountPerExecution` in a single router swap, so execution cost does
not grow with the number of orders.

Each round adds `executedAmountOut * 2^128 / executedAmountIn` to the group
accumulator `accumulatedOutputPerAmountX128`, where `executedAmountIn` is the
group `orderAmount` (execution fee included) and `executedAmountOut` is the router
output after the protocol fee (see Fees).
An order joining at round `r0` stores the current accumulator as its debt and owns

```
amountPerExecution * (acc(min(round, endRound)) - debtX128) / 2^128
```

of output. When the last round of some orders executes, a per-round **mark**
snapshots the accumulator and removes their amount from the group `orderAmount`,
so finished orders are paid without per-round history.

### Lifecycle

1. **CreateOrder** – pulls `amountPerExecution * executionCount + creationFee`
   from the caller (approve `Address()` first) and joins the group. The caller
   also pays for the execution logs of rounds no order covered yet (see Execution
   logs). A new or idle group can run immediately.
2. **ExecuteGroup** – anyone (or only keepers, see Keeper roles) may run a
   group once
   `nextExecutionTimestamp` has passed. The execution fee is paid to the caller
   from the round input, the rest trades on the best pool
   (see Pool selection), and the protocol fee is deducted from its output
   (see Fees). Late execution skips missed slots and keeps the cadence,
   and the next round waits at least the execution gap. The keeper can pass an
   `amountOutMin` quoted for `expectedAmountIn`; it is rescaled if the group
   `orderAmount` changed before inclusion.
3. **Claim** – anyone may trigger; output always goes to the owner, and the
   group's executed logs are released to the caller. The order
   completes once every round has executed and everything is paid.
4. **CancelOrder** – owner only. Pays accrued output and refunds the input of
   unexecuted rounds. The prepaid creation fee is not refunded.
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
- No standing router or protocol fee allowance is left on escrowed funds.
- Prepaid creation fees are tracked in `pendingCreationFees`, apart from order
  escrow and from `pendingProtocolFees`; `WithdrawCreationFee` never touches order
  funds or protocol fees awaiting forwarding.
- Getters return deep copies (`Order.Clone`, `Group.Clone`, `Config.Clone`).
  A stored pointer must never leave the realm: methods of `p/` types run with the
  storing realm's authority, so a caller holding one could mutate state through
  its setters.
- Halt: DCA operations are halted by the order halt switches
  (`gno.land/r/gnoswap/order/halt`, see [Halt](#halt)), not by GnoSwap halt levels.

### Fees

Every fee is a global admin/governance config value in basis points of
`BasisPointDenominator` (`10000`), not a per-order rate:

| Fee | Taken from | Token | Rounding | Goes to | Pending ledger | Setter (cap) |
| --- | --- | --- | --- | --- | --- | --- |
| Creation fee `creationFeeRate` | the order input, at `CreateOrder` | input | up | admin withdrawal (`WithdrawCreationFee`) | `pendingCreationFees` (`GetPendingCreationFeeAmount`) | `SetCreationFeeRate` (1000) |
| Execution fee `executionFeeRate` | each round's input (`executedAmountIn`) | input | down | the `ExecuteGroup` caller | none, paid in the same call | `SetExecutionFeeRate` (50) |
| Protocol fee `protocolFeeRate` | each round's router output (`swapAmountOut`) | output | down | `protocol_fee.AddToProtocolFee` | `pendingProtocolFees` (`GetPendingProtocolFeeAmount`) | `SetProtocolFeeRate` (10000) |

The creation fee is prepaid on top of `amountPerExecution * executionCount` at the
rate in effect at creation and is not refunded on cancel. The two round fees apply
at each `ExecuteGroup`, in this order:

```
executedAmountIn   = group orderAmount
executionFeeAmount = floor(executedAmountIn * executionFeeRate / 10000)  -> caller
swapAmountIn       = executedAmountIn - executionFeeAmount               -> router
swapAmountOut      = router output, after the router fee
protocolFeeAmount  = floor(swapAmountOut * protocolFeeRate / 10000)      -> protocol_fee
executedAmountOut  = swapAmountOut - protocolFeeAmount                   -> orders
```

Each fee is on a different token, so neither is charged on the other. The
accumulator divides `executedAmountOut` by the full `executedAmountIn`, so orders
bear both fees in proportion to their input. The rates in effect at the round apply
to every order of the group, including existing ones. `GetExecutionQuote` reports
`executionFeeAmount`, `swapAmountIn`, `expectedAmountOut`,
`expectedProtocolFeeAmount`, and `expectedOrderAmountOut`; the round's execution
log records `executionFeeAmount` and `protocolFeeAmount`.

#### Protocol fee

`ExecuteGroup` deducts `floor(swapAmountOut * protocolFeeRate / 10000)` from each
round's router output (already net of the router fee) and credits only the rest
to the group accumulator. `protocolFeeRate` is a global config value in basis
points (default `0`, at most `10000`), set by admin or governance with
`SetProtocolFeeRate`.

The fee is taken at execution, not when orders are paid:

- every payout path (`Claim`, `ClaimGroupOrders`, `CancelOrder`) reads the same
  net accumulator, so no path can skip or double-charge the fee;
- a rate change applies to later rounds only, never to output already earned;
- one fee transfer per round instead of one per order, with rounding on the
  round total instead of per order.

The fee is forwarded in the same call with `protocol_fee.AddToProtocolFee`
(approve, then the protocol fee realm pulls it). While protocol fee collection is
halted, or if `AddToProtocolFee` returns an error, the amount is held in the
`pendingProtocolFees` store tree (`GetPendingProtocolFeeAmount(tokenPath)`) and
forwarded with the next round that collects the same token, so a halt never
blocks execution. `amountOutMin` still applies to the router output before the
protocol fee; `GetExecutionQuote` reports `expectedAmountOut`,
`expectedProtocolFeeAmount`, and `expectedOrderAmountOut`.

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
- Releases the group's executed logs once per call (see Execution logs).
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

Each group keeps one `ExecutionLog` per round with the swap result: the pool fee
tier, the input taken from the orders, the execution fee paid, the router output,
the protocol fee paid, and the output credited to the orders. They are read through `GetExecutionLogs(groupID, count)`
only; accounting uses the group accumulator.

The logs belong to the group, not to orders. A round's result is the same for
every order in it, and one log per order would make `ExecuteGroup` cost grow
with the number of orders.

```
first -> ... -> next -> ... -> last
executed        unexecuted
```

The logs form a singly linked list in round order, so every operation is a
pointer update:

| Operation | Who | Work |
| --- | --- | --- |
| allocate the rounds up to `endRound` no order covered yet | `CreateOrder` (owner pays the deposit) | one log per new round |
| fill the round's log in place, advance `next` | `ExecuteGroup` | O(1), no new object |
| release every executed log: `first = next` | `Claim`, `ClaimGroupOrders`, `CancelOrder` | O(1) |
| release every log once no active order remains | same | O(1) |

The VM frees the unlinked logs together and refunds their deposit to the
transaction signer: a fixed amount per round for the keeper that releases them.
Orders sharing rounds pay for each log once.

### Keeper incentives

**Execution logs.** The executed logs released by `Claim` or `ClaimGroupOrders`
refund their storage deposit to the caller, so every delivered round pays the
keeper a fixed refund, whether or not any order finished.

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
| `CreateOrder` (1 execution, joins a group, paid by the user) | 45M | +~4.6 KB | — |
| `CreateOrder` (1,001 new rounds) | 117M | +~1.1 MB (~1.09 KB and ~72k gas per log) | — |
| `ExecuteGroup` (first round of the pair) | 112M | +7.3 KB, mostly first-touch token and protocol-fee ledgers | cost |
| `ClaimGroupOrders` releasing one executed log | 32M | −1,053 B, refund 105,300 ugnot | refund per delivered round |
| `ClaimGroupOrders` finishing 10 orders (`dca_claim_group_orders_refund.txtar`) | 66M | −58.2 KB, refund 5,817,200 ugnot | +2,817,200 ugnot after paying 3,000,000 ugnot for the full 3B gas-wanted |

Logs make `CreateOrder` cost grow with the rounds it adds: at the default
`maxExecutionCount` of 10,000 a fresh group stores about 11 MB of logs.
Refunds go to the signer only while `ugnot` is not a restricted denom; with
`bank.restricted_denoms=["ugnot"]` the chain sends them to the storage fee collector.

**Execution fee.** `ExecuteGroup` pays its caller `executionFeeRate` of the round
input in the input token, and swaps the rest (see Fees). The fee defaults to 0
and is capped at 50 bps.

### Pool selection

Each round picks one direct pool of the pair at execution time:

1. **Candidates**: the existing pools of the pair, one per fee tier, by fee.
2. **Ranking**: the pool whose `DrySwap` of the full round amount
   returns the most output, consuming all input. Ties keep the lower fee tier.

The quote ranks because it already reflects fee, depth, and the round's price
impact. Lowest fee or deepest liquidity alone can pick a worse execution.
If no pool can fill the round, it reverts with `026` and each pool's reason.
The pool used is recorded in the round's execution log (`PoolFee`) and in `DCAGroupExecuted`.

Keepers call `GetExecutionQuote(groupID)`, which evaluates every candidate the
same way, to get the selected pool and `expectedAmountOut` for `swapAmountIn`
(the round input after the execution fee), after the router fee and before the
protocol fee.
Pass `amountIn` as `expectedAmountIn` and derive `amountOutMin` from
`expectedAmountOut`.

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

### Execution gap

A group's next round is at least `minExecutionGapRate` (basis points of the
interval, default `5000`, half an interval) after the previous one, keeping the
slot cadence: a late round skips the slots that fall inside the gap, so it is not
followed right away by the next one. Admin or governance sets it with
`SetMinExecutionGapRate` (`0` keeps the plain cadence).

### No TWAP price guard

Rounds are not gated by a TWAP price guard. The executed amount is enforced by
the best-quote pool selection and the keeper's `amountOutMin`, scaled to the
actual input; a TWAP guard would add an oracle dependency and fail-closed
downtime when a pool's observation history is short, without improving the
executed amount.

### Keeper roles

`gno.land/r/gnoswap/order/keeper` owns a `manager.State`
(`gno.land/p/gnoswap/order/access/manager/v0`) shared by the order realms.
Each realm function is a target (the realm package path) and a selector,
assigned the role allowed to call it, or `PublicRole` for anyone.

- Roles registered at deployment: `DCA_ORDER_KEEPER` (1) and
  `LIMIT_ORDER_KEEPER` (2). Admin or governance adds custom roles with
  `AddRole(label)`, which returns the new role id.
- Administration uses the GnoSwap admin or governance
  (`gno.land/r/gnoswap/access`); the manager's `AdminRole` is never granted.
- Admin or governance calls `GrantRole`, `RevokeRole`, `SetRoleGrantDelay`,
  `SetTargetFunctionRole(s)`, `SetTargetClosed`, and `SetRoleLabel`; members can
  `RenounceRole`.
- DCA's `ExecuteGroup` selector is `PublicRole` at deployment. To restrict
  rounds, assign it to `DCA_ORDER_KEEPER` (or a custom role) and grant the
  role to keeper addresses:

```
keeper.SetTargetFunctionRole("gno.land/r/gnoswap/order/dca", "ExecuteGroup", 1)
keeper.GrantRole(1, <keeper address>)
```

- The caller checked is the account calling `ExecuteGroup` (`MsgCall` signer).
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

Order realms share the halt switches of `gno.land/r/gnoswap/order/halt`,
independent of GnoSwap's halt levels. Each target has an `execute` and a
`withdraw` switch.

- Targets: `dca` and `limit` are registered at deployment; admin or
  governance adds more with `AddTarget(target)` (e.g. `keeper`).
  `GetTargets()` lists them.
- `SetHalted(target, operation, halted)` (admin or governance) turns a switch
  on or off for one target, or for every target with `target` = `all`.
- An operation is halted for a realm when its own target or `all` is on.

| Operation | Blocks in DCA | Blocks in limit |
| --- | --- | --- |
| `execute` | `ExecuteGroup` | `ExecuteOrder` |
| `withdraw` | `Claim`, `CancelOrder`, `ClaimGroupOrders`, `WithdrawCreationFee`, and also `CreateOrder` and `ExecuteGroup` | `CreateOrder`, `ExecuteOrder`, `CancelOrder`, `CleanupExpiredOrders` |

A `withdraw` halt also stops deposits and fills, so no funds are escrowed or
sold while owners cannot withdraw them. During an `execute` halt, deposits and
refunds remain available. DCA's `GetExecutableGroups` lists nothing and
`GetExecutionQuote` reports `"executable":false` when execution is halted.
Reads, configuration, and implementation upgrades remain available.
The switches are reported by `halt.IsHalted(target, operation)` and
`halt.GetHaltedJSON(target)`; halted calls fail with `GNOSWAP-ORDER-DCA-028`
or `GNOSWAP-ORDER-LIMIT-027`.

The order halt is separate from GnoSwap's protocol fee halt: while GnoSwap halts
protocol fee collection, rounds still run and the protocol fee waits in
`pendingProtocolFees` (see Protocol fee); while the order halt stops rounds, no
protocol fee is taken at all.

## Public API

All entry points live on the proxy `gno.land/r/gnoswap/order/dca`.

| Function | Caller | Description |
| --- | --- | --- |
| `CreateOrder(inputToken, outputToken, interval, amountPerExecution, executionCount) uint64` | anyone | Create an order; prepays the global creation fee. |
| `ExecuteGroup(groupID, expectedAmountIn, amountOutMin) (int64, int64)` | anyone | Run the next round of a due group; returns the input and the output credited to orders. |
| `Claim(orderID) int64` | anyone | Pay accrued output to the order owner and release executed logs. |
| `CancelOrder(orderID) (int64, int64)` | owner | Pay accrued output, refund unsold input, close. |
| `ClaimGroupOrders(groupID, startAfterOrderID, maxOrderCount) (int, uint64)` | anyone | Pay a page of a group's orders; returns the claimed order count and next cursor. |
| `SetProtocolFeeRate(protocolFeeRate)` | admin / governance | Set the protocol fee rate in basis points. |
| `SetCreationFeeRate(creationFeeRate)` | admin / governance | Creation fee in bps of the order input (max 1000). |
| `SetExecutionFeeRate(executionFeeRate)` | admin / governance | Fee paid to the `ExecuteGroup` caller, bps of the round input (max 50). |
| `AddAllowedInterval(interval)` / `RemoveAllowedInterval(interval)` | admin / governance | Manage the intervals new orders may use. |
| `SetOrderLimits(minAmountPerExecution, maxExecutionCount)` | admin / governance | Order size limits. |
| `WithdrawCreationFee(tokenPath, recipient, amount)` | admin / governance | Withdraw prepaid creation fees (not protocol fees). |
| `SetMinExecutionGapRate(minExecutionGapRate)` | admin / governance | Minimum gap between a group's rounds, in bps of its interval (max 10000). |
| `SetMaxClaimBatchSize(maxClaimBatchSize)` | admin / governance | Cap the orders one `ClaimGroupOrders` call examines (default 50, max 500). |
| `UpgradeImpl(packagePath)` | admin / governance | Switch implementation version. |

Read-only getters return copies of stored state:
`GetOrder(orderID) (*Order, error)`, `GetGroup(groupID) (*Group, error)`,
`GetConfig() (*Config, error)`, `GetClaimableAmount(orderID) int64`,
`GetGroupIDs(offset, count) ([]string, error)`,
`GetExecutableGroups(cursor, count) ([]*Group, error)`,
`GetOrderIDsByOwner(owner, startAfterID, count) ([]uint64, error)`,
`GetOrderIDsByGroup(groupID, startAfterID, count) ([]uint64, error)`,
`GetExecutionLogs(groupID, count) ([]*ExecutionLog, error)`,
`GetPendingProtocolFeeAmount(tokenPath) int64`, `GetPendingCreationFeeAmount(tokenPath) int64`,
`GetExecutionQuote(groupID) string` (JSON, 64-bit integers as strings),
`GetImplementationPackagePath`, `Address`.
`GetExecutableGroups` pages with the cursor
`pdca.FormatScheduleCursor(group.NextExecutionTimestamp(), group.ID())` of the
last returned group.
The settings are read from the `GetConfig()` copy: `CreationFeeRate()`,
`ExecutionFeeRate()`, `ProtocolFeeRate()`, `MinAmountPerExecution()`,
`MaxExecutionCount()`, `AllowedIntervals()`, `MinExecutionGapRate()`, and
`MaxClaimBatchSize()`.
The admin entry points form `pdca.IDCAOrderAdmin`.

Allowed intervals are admin-managed (`AddAllowedInterval`,
`RemoveAllowedInterval`, one minute to one year). The defaults are `60` (minute),
`3600` (hour), `86400` (day), `604800` (week), and `2592000` (30 days).
Removing an interval only blocks new orders; existing orders and groups of that
interval keep running. At least one interval must stay allowed.

Events: `DCAGroupCreated`, `DCAOrderCreated`, `DCAGroupExecuted`, `DCAOrderClaimed`,
`DCAOrderCancelled`, `DCAGroupOrdersClaimed`, `DCAProtocolFeeCollected`,
`DCAProtocolFeeRateChanged`, `DCAExecutionLogsReleased`, `DCAConfigUpdated`,
`DCACreationFeeWithdrawn`, `DCAAllowedIntervalUpdated` (the keeper realm emits
`RoleLabel`, `RoleGranted`, `RoleRevoked`, `RoleGrantDelayChanged`, `TargetClosed`,
`TargetFunctionRoleUpdated`; `order/halt` emits `OrderHaltUpdated` and
`OrderHaltTargetAdded`). Events carry the accumulator state so indexers can
compute claimable amounts without state queries.

<details>
<summary>Error codes</summary>

| Code                    | Meaning                                                      |
| ----------------------- | ------------------------------------------------------------ |
| `GNOSWAP-ORDER-DCA-000` | spoofed realm on a store write                               |
| `001` / `002`           | no pool connects the pair / inputToken equals outputToken    |
| `003`                   | interval not allowed                                         |
| `004` / `005`           | invalid amount / number of executions                        |
| `006` / `008`           | order not found / caller is not the owner                    |
| `009` / `010`           | group not found / group not executable yet                   |
| `011`                   | swap result mismatch                                         |
| `012` / `013` / `014`   | invalid config / address / insufficient pending creation fee |
| `015` / `016`           | invalid accounting state / overflow                          |
| `017` / `021`           | re-entrant call / upgrade during execution                   |
| `020`                   | invalid cursor                                               |
| `022`                   | accrued output exceeds one transfer; claim before cancelling |
| `025`                   | caller is not an authorized keeper                           |
| `026`                   | no pool can fill the round                                   |
| `027`                   | protocol fee rate outside [0, 10000]                         |
| `028`                   | operation halted                                             |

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
editing it. The protocol fee path needs a GnoSwap whose `AddToProtocolFee`
accepts the DCA realm (see Protocol fee):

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
| `make test-integration`                                                         | all txtar tests                                              |
| `make test-integration TEST=order_dca_lifecycle`                                | one txtar test                                               |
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
make test-pkg PKG=gno.land/r/gnoswap/order/dca/impl/v0 RUN=TestSetCreationFeeRate EVENTS=1
make test-integration TEST=order_dca_lifecycle   # full node log
make clean-logs
```

### Unit tests

- `contracts/p/gnoswap/order/dca/v0`: domain types, group execution logs, scheduling,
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
| `dca_cancel_fee_validation_filetest.gno` | cancel/refund, creation fee, validation errors       |
| `dca_halt_filetest.gno`                  | `order/halt` execute and withdraw switches for DCA, another target, and every target; adding targets |
| `dca_execution_fee_filetest.gno` | global execution fee paid to the executor, quote reports it, orders share net output |
| `dca_allowed_interval_filetest.gno` | removing an interval blocks new orders but keeps existing ones running; added intervals open new groups |
| `dca_claim_group_orders_filetest.gno` | paged `ClaimGroupOrders`, bulk execution log release, cancel/join between pages, `maxClaimBatchSize` cap, completion and index cleanup, dust bound |
| `dca_protocol_fee_filetest.gno` | `SetProtocolFeeRate` access and bounds, fee deduction and forwarding, pending fee while halted |
| `dca_pool_selection_filetest.gno` | best quote wins over lowest fee, quote matches execution |
| `dca_execution_gap_filetest.gno` | minimum gap after a late round, admin-only setter, zero gap keeps the cadence |
| `dca_keeper_filetest.gno` | keeper roles restrict `ExecuteGroup`, custom roles, revocation, public again |
| `dca_multi_user_filetest.gno`            | multiple orders sharing a group, pro-rata output     |

### Integration tests (txtar)

`tests/integration/testdata/*.txtar` start an in-process gno.land node with the
GnoSwap stack and the DCA packages loaded at genesis, then drive it with real
`gnokey` transactions. Files are linked into
`tmp/gno/gno.land/pkg/integration/testdata` as `order_<name>.txtar`.

`dca_lifecycle.txtar` exercises keeper roles with real signed transactions.

`dca_claim_group_orders_refund.txtar` checks the keeper incentive: claiming ten
finished orders refunds more storage deposit than the keeper pays in fees.
`dca_lifecycle.txtar` checks that releasing an executed log while orders are still
running refunds its storage to the keeper, and the creation fee guard.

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
optionally configure fees, order limits, allowed intervals, and the execution gap
with the admin key. Defaults: creation, execution, and protocol fee 0 bps,
minimum 1 unit per round, at most 10,000 rounds, the five default intervals,
and at most 50 orders per `ClaimGroupOrders` page.

Keepers poll `GetExecutableGroups(cursor, count)` and call `ExecuteGroup` for each
due group.
