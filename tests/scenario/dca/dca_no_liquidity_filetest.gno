// PKGPATH: gno.land/r/demo/main

// DCA order - ExecuteGroup when no pool can fill the round. With two pools
// of the pair (both quoted), an empty or too-thin pool set fails with
// [GNOSWAP-ORDER-DCA-026] before any write: escrow, round, schedule, and
// logs stay intact, and the round runs once a pool can fill it.
// A pair with a single pool is not quoted: the router reverts mid-swap
// ([GNOSWAP-ROUTER-020]). A chain reverts that whole transaction (see
// tests/integration/testdata/dca_revert_atomicity.txtar), but filetest
// revive keeps the writes made before the abort, so it is not exercised here.

package main

import (
	"strings"
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	println("[SCENARIO] 1. Two empty FOO/BAR pools: orders are accepted (a pool exists)")
	testing.SetRealm(h.AdminRealm)
	h.SetupFaucet(0, cur)
	h.GrantKeeper(0, cur, h.KeeperAddr)
	h.CreatePool(0, cur, h.Fee500)
	h.CreatePool(0, cur, h.Fee3000)
	h.SetExecutionFeeRate(0, cur, 30)

	alice := h.User("alice")
	testing.SetRealm(alice)

	order := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 50_000, 3)
	h.SkipToNext(groupID)

	quote := dca.GetExecutionQuote(groupID)
	h.Eq("", h.Field(quote, "selectedPool"))
	h.Eq("0", h.Field(quote, "expectedAmountOut"))
	h.Ok(strings.Count(quote, `"eligible":false`) == 2, quote)
	h.Ok(strings.Contains(quote, "quote consumed 0 of 50000 input"), quote)

	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-026] no eligible pool", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	h.Eq(int64(150_000), h.Escrow(h.FooPath))
	h.Eq(int64(0), h.BalanceOf(h.BarPath, h.KeeperAddr))
	h.Eq(groupID, h.DueIDs(dca.GetExecutableGroups("", 10))) // still due
	h.CheckAll()

	println("[SCENARIO] 2. Thin liquidity in both pools: still 026, nothing changes")
	testing.SetRealm(h.AdminRealm)
	h.Mint(0, cur, h.Fee500, "1000", -100, 100)
	h.Mint(0, cur, h.Fee3000, "1000", -120, 120)

	quote = dca.GetExecutionQuote(groupID)
	h.Ok(strings.Count(quote, "of 50000 input") == 2, quote) // both pools consume part only
	testing.SetRealm(h.KeeperRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-026]", func() { dca.ExecuteGroup(cross(cur), groupID, 0, 0) })
	h.CheckAll()
	println("[INFO] thin quote:", quote)

	println("[SCENARIO] 3. Deep liquidity in the 3000 pool: the round runs there with exact amounts")
	testing.SetRealm(h.AdminRealm)
	h.Mint(0, cur, h.Fee3000, "10000000", -12000, 12000)

	r := h.Quote(groupID)
	h.Eq(h.Fee3000, r.PoolFee)
	h.Ok(strings.Contains(r.JSON, `"ineligibleReason":"quote consumed`), r.JSON) // the 500 pool stays thin
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.SkipToNext(groupID)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Cancel(0, cur, order)
	h.Eq(int64(50_000), order.Refunded)

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Two empty FOO/BAR pools: orders are accepted (a pool exists)
// [INFO] keeper granted=keeper
// [INFO] config executionFeeRate=30
// [INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=50000 rounds=1-3 deposit=150000 next=1234567920
// [INFO] log order=1 logs=[1-3]
// [INFO] escrow FOO=150000 BAR=0 pendingProtocolFee=FOO:0,BAR:0
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-026] no eligible pool"
// [SCENARIO] 2. Thin liquidity in both pools: still 026, nothing changes
// [EXPECT] abort contains="[GNOSWAP-ORDER-DCA-026]"
// [INFO] thin quote: {"groupId":"gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0","inputToken":"gno.land/r/onbloc/foo.FOO","outputToken":"gno.land/r/onbloc/bar.BAR","amountIn":"50000","executable":true,"selectedPool":"","expectedAmountOut":"0","executionFeeRate":"30","expectedExecutionFeeAmount":"0","protocolFeeRate":"15","expectedProtocolFeeAmount":"0","expectedOrderAmountOut":"0","candidates":[{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:500","eligible":false,"ineligibleReason":"quote consumed 1007 of 50000 input","amountOut":"0"},{"poolPath":"gno.land/r/onbloc/bar.BAR:gno.land/r/onbloc/foo.FOO:3000","eligible":false,"ineligibleReason":"quote consumed 1011 of 50000 input","amountOut":"0"}]}
// [SCENARIO] 3. Deep liquidity in the 3000 pool: the round runs there with exact amounts
// [INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=50000 swapOut=49664 routerFee=74 executionFee=148 protocolFee=74 orderOut=49442 next=1234567980
// [INFO] escrow FOO=100000 BAR=49442 pendingProtocolFee=FOO:0,BAR:0
// [INFO] round group=FOO>BAR:60:0 round=2 executor=keeper amountIn=50000 swapOut=49443 routerFee=74 executionFee=148 protocolFee=74 orderOut=49221 next=1234568040
// [INFO] escrow FOO=50000 BAR=98663 pendingProtocolFee=FOO:0,BAR:0
// [INFO] cancel order=1 owner=alice refund=50000 paid=98662 claimedAmount=98662
// [INFO] escrow FOO=0 BAR=1 pendingProtocolFee=FOO:0,BAR:0
// [SCENARIO] done
