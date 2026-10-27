# Limit Orders

GnoSwap limit orders escrow input for a token pair and owner-net minimum. Each quote and fill must include a direct-pool `routePath` selected by the off-chain caller; the contract uses only that supplied route and does not store it, search for a better pool, or fall back to an alternative. The shared keeper policy restricts `ExecuteOrder` to `LIMIT_ORDER_KEEPER` by default, with no admin bypass.

For repository-wide toolchain setup and test-runner options, see [Getting started](../README.md#getting-started) and [Testing](../README.md#testing).

## Packages

| Package | Module path | Responsibility |
| --- | --- | --- |
| Pure package | `gno.land/p/gnoswap/order/limit/v0` | `Order`, `Config`, proxy/implementation interfaces, key encoding, and widened arithmetic. |
| Proxy realm | `gno.land/r/gnoswap/order/limit` | Permanent entry point; owns the KV store, escrow address, and upgrade switch. |
| Implementation | `gno.land/r/gnoswap/order/limit/impl/v0` | Order operations, validation, configuration, queries, and events. |

The proxy owns the store and escrow address. Implementations share the versioned pure interfaces and proxy-owned B+trees. Future implementation versions can use the store's `ext:`-namespaced extension accessors; typed proxy accessors are fixed when deployed. `UpgradeImpl` requires admin or governance.

## Lifecycle and execution

1. Approve the proxy's `Address()` to spend `tokenIn`, then call `CreateOrder`. It escrows `amountIn` and snapshots the execution fee rate only; the fee recipient is global configuration, not an order field.
2. A caller authorized by the shared keeper policy supplies a positive input no greater than the order's remaining balance and a `routePath` for every partial or full fill. No route is pinned at creation and multi-hop routes are not supported.
3. A successful fill pays the owner immediately and reads `Config.FeeRecipient()` just before transferring the execution fee. Remaining input stays in escrow; the final fill marks the order `EXECUTED`.
4. The owner may call `CancelOrder` to refund unsold input. After the deadline, cancellation refunds the same way but marks the order `EXPIRED`.
5. Anyone may page through `CleanupExpiredOrders` to expire and refund orders. Reaching the deadline blocks execution, but does **not** schedule a refund transaction. No automatic cleanup service is included.

Terminal orders remain in state and owner listings with status `EXECUTED`, `CANCELLED`, or `EXPIRED`. Refunds are recorded separately from traded input. There is no separate claim or withdrawal step.

Tokens must be distinct, registered GRC20 keys, such as `gno.land/r/onbloc/foo.FOO`, not bare realm paths or addresses. Creation requires at least one existing direct pool for the pair, even if it has no executable liquidity, but it does not select or store a route. Native coins are not accepted; use registered wrapped tokens where appropriate.

## Keeper authorization

`gno.land/r/gnoswap/order/keeper` maps the permanent limit proxy target and `ExecuteOrder` selector to `LIMIT_ORDER_KEEPER` (role 2) by default. No accounts receive that role automatically; admin and governance have no implicit execution bypass. Admin or governance must grant it to execution callers before fills can run.

Authorization uses the immediate caller, not the transaction origin or implementation package path. A consumer realm must itself hold the configured role, even when its caller is a keeper. The administrator may select a custom role or `PublicRole`; a closed target denies execution regardless of role. Unauthorized fills fail with `GNOSWAP-ORDER-LIMIT-026`.

Owner cancellation and public expiry cleanup do not require a keeper role. Quotes remain caller-agnostic: `executable` does not imply that the caller is authorized. Check `keeper.IsAuthorized` separately when preparing a fill transaction.

## Halt policy

`gno.land/r/gnoswap/order/halt` controls two independent operations for the `limit` target. A switch is effective when either `limit` or `all` is halted; DCA-specific switches do not affect limit orders.

| Halted operation | Blocked entry points | Still available |
| --- | --- | --- |
| `execute` | `ExecuteOrder` | Creation, owner cancellation, public expiry cleanup, queries, administration |
| `withdraw` | `CreateOrder`, `ExecuteOrder`, `CancelOrder`, `CleanupExpiredOrders` | Queries, configuration, implementation upgrades |

A withdrawal halt also blocks deposits and sales: funds must not enter escrow or be sold while owners cannot recover them. Expired orders remain pending until refunds resume; lifting a halt does not itself send a refund. Reads do not change stored status. Administration remains subject to its normal authorization checks.

Halted operations fail with `GNOSWAP-ORDER-LIMIT-027` and the blocking operation. `GetExecutionQuote` reports `executable: false` and the same reason while execution or withdrawals are halted. It does not check the querying caller's keeper role.

## Price and fees

The off-chain caller chooses a route independently for each quote or fill. `routePath` must use the order's input-to-output direction and Router format `tokenIn:tokenOut:fee`, where `fee` is the decimal fee tier; it identifies exactly one direct pool. A quote and each fill perform one `DrySwapRoute` preflight against only that path; a fill then invokes the Router on it. The contract does not rank pools, promise that the caller's choice is optimal, or automatically fall back to another pool. The route is not stored. A malformed, reversed, order-mismatched, multihop, split, or missing-pool route is rejected with `[GNOSWAP-ORDER-LIMIT-028]`; an unusable or stale supplied route also fails without substitution. `routePath` follows token direction, while the canonical `poolPath` reported by the quote and `LimitOrderFilled` may differ when the order runs in reverse token order.

`minAmountOut` is the original owner-net output target for the whole order, before applying `slippageBps`. For a fill of `fillInput`, the owner must receive at least:

```text
ceil(minAmountOut * fillInput * (10000 - slippageBps) / (amountIn * 10000))
```

Slippage can permit execution below the original target ratio; use zero slippage for a strict ratio. Orders use the token pair's exchange ratio, not a USD-price trigger.

The default order execution fee is **50 bps (0.5%)**, paid in the output token to the current global `feeRecipient`, not to the caller. The order's `feeBps` stays fixed from creation. Each fill charges the increase of `floor(cumulative Router-net output * feeBps / 10000)`, so splitting fills cannot evade fee rounding. Pool and Router fees are separate; the Router uses its current fee at execution.

The initial recipient is the DevOps address resolved when Config is first created. Admin or governance can change it with `SetFeeRecipient`; the new value applies to every subsequent fee transfer, including orders created before the change and the next partial fill of an existing order. Already transferred fees are not moved, and changing the recipient does not change an order's fee rate or cumulative fee rounding. Changing the DevOps role address alone does not update this Config value.

`routerNetOutput` and cumulative `grossOutput` are net of Router fees but before the order execution fee. The owner-net minimum is checked after both fees. Amounts and cumulative output must fit `int64`; arithmetic intermediates use `uint256` and are checked against the read-only `maxInt64U256` bound.

Execution requires the Router to consume the full requested input. It verifies actual token balance deltas, clears Router allowance, and updates accounting before owner and recipient payments.

## Configuration

Admin or governance can update these parameters:

| Setter | Default | Allowed values / effect |
| --- | --- | --- |
| `SetExecutionFeeBps` | 50 bps | 0–50; snapshotted into new orders only. |
| `SetFeeRecipient` | DevOps address at Config initialization | Valid Gno address; read immediately before each execution fee transfer, including for existing orders. |
| `SetOrderDeadlines` | 300–2,592,000 seconds | `minDuration >= 300`, `maxDuration <= 2,592,000`, and `minDuration <= maxDuration`; applies to new orders. |
| `SetMaxCleanupBatch` | 100 records | 1–500; caps records examined by later cleanup calls. |

Slippage is bounded to 0–1,000 bps. Read-only ID queries cap each page at 100. Reactivating the same implementation preserves configuration and existing order state; initialization creates only missing store keys.

## Public API

Call the permanent proxy, not `impl/v0`. Shared implementation and store interfaces are in [`types.gno`](../contracts/p/gnoswap/order/limit/v0/types.gno).

```go
func Address() address
func CreateOrder(cur realm, tokenIn, tokenOut string,
    amountIn, minAmountOut, slippageBps, expiredAt int64) uint64
func ExecuteOrder(cur realm, orderID uint64, amountIn int64,
    routePath string) (actualInput int64, routerNetOutput int64)
func CancelOrder(cur realm, orderID uint64) (refundIn int64)
func CleanupExpiredOrders(cur realm, startAfterOrderID uint64,
    maxOrders int) (expired int, nextCursor uint64)

func SetExecutionFeeBps(cur realm, feeBps int64)
func SetFeeRecipient(cur realm, recipient address)
func SetOrderDeadlines(cur realm, minDuration, maxDuration int64)
func SetMaxCleanupBatch(cur realm, maxOrders int64)
func UpgradeImpl(cur realm, packagePath string)
func GetImplementationPackagePath() string

func GetOrderJSON(orderID uint64) string
func GetConfigJSON() string
func GetOrderIDs(startAfterID uint64, count int) string
func GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string
func GetExecutionQuote(orderID uint64, amountIn int64, routePath string) string
```

`expiredAt` is a Unix timestamp in seconds. IDs are `uint64`; token amounts, fee rates, and timestamps are `int64`. Execution requires an explicit positive amount; `GetExecutionQuote` treats zero as the remaining input. `routePath` is required for both calls and is built in input-to-output order, for example:

```go
routePath := tokenIn + ":" + tokenOut + ":" + decimalFee
quote := GetExecutionQuote(orderID, amountIn, routePath)
actualInput, routerNetOutput := ExecuteOrder(cur, orderID, amountIn, routePath)
```
The added `routePath` argument changes the proxy ABI: integrations must supply it to both quote and execution calls. There is no route-less compatibility call, and the contract does not infer or persist a route from a quote.

### Queries and pagination

- `GetOrderJSON` returns `""` for an unknown ID. Otherwise it includes the stored terms, fee-rate snapshot, status, `filledInput`, `refundedInput`, `remainingInput`, `grossOutput`, `executionFee`, and cumulative `userOutput`; it includes neither `feeRecipient` nor a fixed pool path. `active` checks status, deadline, and remaining input; `expired` means the deadline has passed, whether or not cleanup has run.
- `GetConfigJSON` returns the current `executionFeeBps`, `feeRecipient`, duration bounds, and cleanup limit. Read `feeRecipient` here instead of from order JSON; it describes the current destination for future fee transfers, not a historical destination.
- JSON numbers, including IDs and timestamps, are strings to preserve 64-bit precision in clients; boolean flags are JSON booleans.
- ID getters return comma-separated IDs strictly greater than `startAfterID`, in numeric order, including terminal history. Start at 0, then pass the last returned ID. Nonpositive counts return `""`; counts above 100 are clamped.
- Cleanup examines at most `min(maxOrders, maxCleanupBatch)` records, including terminal and unexpired orders. It returns a nonzero `nextCursor` while more records remain, and 0 when exhausted. Continue when the cursor is nonzero even if `expired` is zero.
- `GetExecutionQuote` returns `""` for an unknown order. It simulates only the supplied `routePath` and reports its canonical `poolPath` (empty when validation fails or a halt blocks quoting), requested `amountIn`, `routerNetOutput`, incremental `executionFee`, `userOutput`, `minimumUserOutput`, `executable`, and `error`. It does not execute or reserve liquidity. `executable` considers the supplied route's economics and shared halt policy, but not keeper identity; it is not a transaction guarantee. Execution rechecks authorization, state, balances, and downstream restrictions.

### Events and errors

Order events are `LimitOrderCreated`, `LimitOrderFilled`, `LimitOrderCompleted`, `LimitOrderCancelled`, and `LimitOrderExpired`. All include immediate-caller context (`prevAddr`, `prevRealm`); the order owner is a separate field. Creation, completion, and refund events do not imply a fixed pool; fill events include the actual canonical `poolPath` and distinguish Router-net output, owner output, and incremental fee. The fill event reports the pool used, not the caller's directional `routePath`. Terminal events include final accounting. Configuration changes emit `LimitOrderConfigUpdated` with `key`, `prevValue`, and `newValue`.

`LimitOrderCreated` includes the order's snapshotted `feeBps`, but no `feeRecipient`. Recipient changes emit `LimitOrderConfigUpdated` with `key: "feeRecipient"` and the old/new address strings in `prevValue`/`newValue`. Consumers that previously read a recipient from order JSON or creation events must use `GetConfigJSON` for the current setting; actual token transfer events identify historical payment destinations.

Limit-order errors use stable `[GNOSWAP-ORDER-LIMIT-NNN]` codes. Invalid caller-supplied routes use `[GNOSWAP-ORDER-LIMIT-028]`. Expected internal failures return errors; entry points panic with their string messages. Dependency errors, including access-control errors, may retain their original format. See the [domain](../contracts/p/gnoswap/order/limit/v0/errors.gno), [implementation](../contracts/r/gnoswap/order/limit/impl/v0/errors.gno), and [proxy](../contracts/r/gnoswap/order/limit/errors.gno) error definitions.

## Project layout

```text
contracts/p/gnoswap/order/limit/v0/       # domain types, interfaces, helpers, unit tests
contracts/r/gnoswap/order/limit/           # permanent proxy, store, implementation upgrades, unit tests
contracts/r/gnoswap/order/limit/impl/v0/   # implementation and unit tests
tests/scenario/limit/                     # nine limit_*_filetest.gno scenarios
tests/integration/testdata/limit_lifecycle.txtar
```

## Tests

The pure-domain tests cover proportional rounding, cumulative fee boundaries, overflow, expiry, refund-once behavior, and numeric/owner key ordering. Proxy tests cover store write authorization, extension isolation, and implementation upgrades.

The nine filetests in `tests/scenario/limit/` cover lifecycle and balances, factory-token registry keys, fee snapshots and configuration authorization, same-version upgrades, bounded expiry cleanup, historical pagination, slippage in both directions, backend-supplied direct-route execution in `limit_order_injected_route_filetest.gno`, keeper grant/revoke, role remapping, target closure, independent/global halt switches, refund resumption, and DCA/limit isolation. Assertions panic on failure.

The basic lifecycle scenario changes the global recipient after order creation and again between partial fills of the same order. Exact recipient and owner balances verify the transfer-time lookup and unchanged cumulative fee accounting. Unauthorized, empty-address, and malformed-address updates are rejected without changing configuration. The node lifecycle fixture also verifies setter authorization and a fee payment to the new recipient for an already-created order.

The node lifecycle fixture at `tests/integration/testdata/limit_lifecycle.txtar` submits real local transactions and checks the revised ABI, typed results, supplied-route quote/fill `poolPath`, partial-fill payout, owner-only cancellation and refunds, fee snapshots across configuration changes and upgrades, paged history, and rejection of invalid or unfillable supplied routes with preserved escrow. A deployed consumer realm proves immediate-caller authorization in both directions: a keeper signer cannot bypass an unauthorized realm, and an authorized realm can fill for a non-keeper signer. Execute/withdraw halt transactions check quote eligibility, unchanged escrow/accounting on rejection, and resumed fills and refunds. Live fills enforce the owner-net minimum, full requested input, custody balance deltas, and Router allowance reset.

```sh
make test-integration TEST=order_limit_lifecycle
```

## Deployment

No external-chain deployment workflow is included. With compatible GnoSwap dependencies and the shared keeper and halt realms available, publish the pure package, permanent proxy, and `impl/v0` in that order. The implementation's `init` registers it with the proxy. Grant `LIMIT_ORDER_KEEPER` to execution callers and verify `keeper.IsAuthorized` for the proxy target. Verify `GetImplementationPackagePath()` and `GetConfigJSON()`, the effective `limit` halt switches, registered tokens and pools, and the configured `feeRecipient` before accepting deposits. Its initial value is the DevOps address; use `SetFeeRecipient` to select a different destination. Users must approve the proxy address, not an implementation address.
