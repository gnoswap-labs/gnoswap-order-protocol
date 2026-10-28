// PKGPATH: gno.land/r/demo/main

// DCA order - SetProtocolFeeRate between rounds: each round collects exactly
// floor(swapAmountOut * rate / 10000) at the rate in effect when it executes
// (0, 1%, 2.5%, the 10% maximum, 0), independently of the execution fee
// taken from the same swap output; a change never alters output already
// earned, and
// while GnoSwap protocol fee collection is halted the DCA fee and the router
// fee are held pending and forwarded in full by the next round.

package main

import (
	"testing"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var groupID = h.FooBar(h.Minute)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetExecutionFeeRate(0, cur, 20)

	alice, bob := h.User("alice"), h.User("bob")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 10_000, 8)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 3_000, 8)
	g := h.ModelGroup(groupID)

	println("[SCENARIO] 1. Invalid rates and non-admin callers are rejected")
	testing.SetRealm(h.AdminRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-027]", func() { dca.SetProtocolFeeRate(cross(cur), 1001) })
	h.Aborts("[GNOSWAP-ORDER-DCA-027]", func() { dca.SetProtocolFeeRate(cross(cur), -1) })
	testing.SetRealm(alice)
	h.Aborts("unauthorized", func() { dca.SetProtocolFeeRate(cross(cur), 100) })

	println("[SCENARIO] 2. Each round collects exactly the rate in effect")

	for i, rate := range []int64{0, 100, 250, 1000, 0} {
		claimableBefore := dca.GetClaimableAmount(aliceOrder.ID)

		testing.SetRealm(h.AdminRealm)
		h.SetProtocolFeeRate(0, cur, rate)
		h.Eq(claimableBefore, dca.GetClaimableAmount(aliceOrder.ID)) // earned output unchanged

		h.SkipToNext(groupID)
		r := h.Quote(groupID)
		h.Eq(r.SwapOut*rate/h.BPS, r.ProtocolFee)
		pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

		testing.SetRealm(h.KeeperRealm)
		_, out := h.Execute(0, cur, groupID)
		h.Eq(r.RouterFee+r.ProtocolFee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfBefore)
		h.Eq(r.SwapOut*20/h.BPS, r.ExecutionFee) // both fees on the same base
		h.Eq(r.SwapOut-r.ExecutionFee-r.ProtocolFee, out)

		if rate == 1000 {
			h.Eq(r.SwapOut/10, r.ProtocolFee) // the 10% maximum
		}

		println(ufmt.Sprintf("[INFO] round %d rate %d swapOut %d protocolFee %d routerFee %d out %d",
			i+1, rate, r.SwapOut, r.ProtocolFee, r.RouterFee, out))
	}

	println("[SCENARIO] 3. GnoSwap protocol fee halt: the 5% fee is held pending")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeRate(0, cur, 500)
	h.SetProtocolFeeHalted(0, cur, true)
	h.SkipToNext(groupID)

	r := h.Quote(groupID)
	pfBefore := h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(pfBefore, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr))
	h.Eq(r.ProtocolFee, dca.GetPendingProtocolFeeAmount(h.BarPath))
	println("[INFO] pending after the halted round:", r.ProtocolFee, "router pending:", r.RouterFee)

	println("[SCENARIO] 4. The unhalted round at 3% forwards the pending fees and its own")
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeRate(0, cur, 300)
	h.SetProtocolFeeHalted(0, cur, false)
	h.SkipToNext(groupID)

	r2 := h.Quote(groupID)
	pfBefore = h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)

	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	h.Eq(r.ProtocolFee+r.RouterFee+r2.ProtocolFee+r2.RouterFee, h.BalanceOf(h.BarPath, h.ProtocolFeeAddr)-pfBefore)
	h.Eq(int64(0), dca.GetPendingProtocolFeeAmount(h.BarPath))

	println("[SCENARIO] 5. Claims pay the net output of every round")
	h.Eq(uint64(7), g.Round)
	testing.SetRealm(h.AdminRealm)
	h.SetProtocolFeeRate(0, cur, 0)
	h.SkipToNext(groupID)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, groupID)
	testing.SetRealm(alice)
	h.Claim(0, cur, aliceOrder)
	testing.SetRealm(bob)
	h.Claim(0, cur, bobOrder)
	h.Eq(int64(0), h.Escrow(h.FooPath))
	println("[INFO] alice paid", aliceOrder.Paid, "bob paid", bobOrder.Paid, "dust", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Invalid rates and non-admin callers are rejected
// [SCENARIO] 2. Each round collects exactly the rate in effect
// [INFO] round 1 rate 0 swapOut 12967 protocolFee 0 routerFee 19 out 12942
// [INFO] round 2 rate 100 swapOut 12954 protocolFee 129 routerFee 19 out 12800
// [INFO] round 3 rate 250 swapOut 12940 protocolFee 323 routerFee 19 out 12592
// [INFO] round 4 rate 1000 swapOut 12927 protocolFee 1292 routerFee 19 out 11610
// [INFO] round 5 rate 0 swapOut 12914 protocolFee 0 routerFee 19 out 12889
// [SCENARIO] 3. GnoSwap protocol fee halt: the 5% fee is held pending
// [INFO] pending after the halted round: 645 router pending: 19
// [SCENARIO] 4. The unhalted round at 3% forwards the pending fees and its own
// [SCENARIO] 5. Claims pay the net output of every round
// [INFO] alice paid 77223 bob paid 23166 dust 1
// [SCENARIO] done
