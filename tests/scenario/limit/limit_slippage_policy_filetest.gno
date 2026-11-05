// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/common/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/order/limit/impl/v1"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	slippageInput  = "gno.land/r/onbloc/foo.FOO"
	slippageOutput = "gno.land/r/onbloc/bar.BAR"
)

var (
	slippageAdmin      = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	slippageGovernance = access.MustGetAddress(prbac.ROLE_GOVERNANCE.String())
	slippageOwner      = testutils.TestAddress("slippage-owner")
)

type slippagePolicyState struct {
	expiresAt    int64
	oldID, newID uint64
}

func main(cur realm) {
	state := setupSlippagePolicy(cur)
	checkDefaultSlippagePolicy(cur, state)
	raiseSlippagePolicy(cur, state)
	lowerSlippagePolicyAndUpgrade(cur, state)
	fillAtOriginalSlippage(cur, state)
	checkSlippagePolicyBoundaries(cur, state)
	println("[SCENARIO] done")
}

func setupSlippagePolicy(cur realm) *slippagePolicyState {
	testing.SetRealm(testing.NewUserRealm(slippageAdmin))
	h.CreatePool(0, cur, 500)
	h.Fund(0, cur, slippageInput, slippageOwner, 10_000_000)
	h.Fund(0, cur, slippageOutput, slippageOwner, 10_000_000)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, slippageOwner)
	lo.SetExecutionFeeRate(cross(cur), 0)

	testing.SetRealm(testing.NewUserRealm(slippageOwner))
	h.Mint(0, cur, 500, "1000000")
	foo.Approve(cross(cur), lo.Address(), 10_000)

	return &slippagePolicyState{expiresAt: time.Now().Unix() + 3600}
}

func checkDefaultSlippagePolicy(cur realm, state *slippagePolicyState) {
	println("[SCENARIO] 1. The default 10% cap rejects higher slippage and owner configuration changes")
	h.Eq(int64(1000), lo.GetConfig().MaxSlippageBps())
	h.Info("Initial slippage policy")
	h.Detail("maximum slippage bps", lo.GetConfig().MaxSlippageBps())
	h.Aborts(0, cur, "max 10.00% (1000 bps), got 1001 bps", func() {
		lo.CreateOrder(cross(cur), slippageInput, slippageOutput, 1000, 1100, 1001, state.expiresAt)
	})
	h.Aborts(0, cur, "unauthorized", func() { lo.SetMaxSlippageBps(cross(cur), 2000) })
	println()
}

func raiseSlippagePolicy(cur realm, state *slippagePolicyState) {
	println("[SCENARIO] 2. Admin raises the cap to 20%; invalid requests preserve policy and escrow")
	testing.SetRealm(testing.NewUserRealm(slippageAdmin))
	lo.SetMaxSlippageBps(cross(cur), 2000)
	h.Info("Admin updates the cap")
	h.Detail("maximum slippage bps", lo.GetConfig().MaxSlippageBps())

	for _, invalid := range []int64{-1, 10001} {
		h.Detail("rejected cap bps", invalid)
		h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-021]", func() { lo.SetMaxSlippageBps(cross(cur), invalid) })
		h.Eq(int64(2000), lo.GetConfig().MaxSlippageBps())
	}

	testing.SetRealm(testing.NewUserRealm(slippageOwner))
	balance, allowance := foo.BalanceOf(slippageOwner), foo.Allowance(slippageOwner, lo.Address())

	h.Aborts(0, cur, "max 20.00% (2000 bps), got 2001 bps", func() {
		lo.CreateOrder(cross(cur), slippageInput, slippageOutput, 1000, 1100, 2001, state.expiresAt)
	})
	h.Eq(balance, foo.BalanceOf(slippageOwner))
	h.Eq(allowance, foo.Allowance(slippageOwner, lo.Address()))
	h.Info("Rejected creation preserves owner funds and approval")
	h.Detail("owner input delta", foo.BalanceOf(slippageOwner)-balance)
	h.Detail("allowance delta", foo.Allowance(slippageOwner, lo.Address())-allowance)
	state.oldID = lo.CreateOrder(cross(cur), slippageInput, slippageOutput, 1000, 1100, 2000, state.expiresAt)
	h.Eq(uint64(1), state.oldID)
	h.Info("Owner creates an order at the raised cap without consuming an ID on rejection")
	h.Detail("order ID", state.oldID)
	h.Detail("order slippage bps", lo.GetOrder(state.oldID).SlippageBps())
	println()
}

func lowerSlippagePolicyAndUpgrade(cur realm, state *slippagePolicyState) {
	println("[SCENARIO] 3. Governance lowers the cap to zero; an upgrade preserves existing order terms")
	testing.SetRealm(testing.NewUserRealm(slippageGovernance))
	lo.SetMaxSlippageBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(slippageAdmin))
	lo.UpgradeImpl(cross(cur), "gno.land/r/gnoswap/order/limit/impl/v1")
	h.Eq(int64(0), lo.GetConfig().MaxSlippageBps())
	h.Eq(int64(2000), lo.GetOrder(state.oldID).SlippageBps())
	h.Info("Policy and existing terms after upgrade")
	h.Detail("implementation", lo.GetImplementationPackagePath())
	h.Detail("maximum slippage bps", lo.GetConfig().MaxSlippageBps())
	h.Detail("existing order slippage bps", lo.GetOrder(state.oldID).SlippageBps())

	testing.SetRealm(testing.NewUserRealm(slippageOwner))
	h.Aborts(0, cur, "max 0.00% (0 bps), got 1 bps", func() {
		lo.CreateOrder(cross(cur), slippageInput, slippageOutput, 1000, 1100, 1, state.expiresAt)
	})
	state.newID = lo.CreateOrder(cross(cur), slippageInput, slippageOutput, 1000, 1100, 0, state.expiresAt)
	h.Eq(state.oldID+1, state.newID)
	h.Info("Only zero-slippage terms are accepted for the new order")
	h.Detail("order ID", state.newID)
	h.Detail("order slippage bps", lo.GetOrder(state.newID).SlippageBps())
	println()
}

func fillAtOriginalSlippage(cur realm, state *slippagePolicyState) {
	println("[SCENARIO] 4. The existing 20% order still fills below the new order's zero-slippage minimum")

	oldMinimum, err := lo.GetOrder(state.oldID).MinimumUserOutput(1000)
	h.Ok(err == nil, "existing order has a valid minimum")
	h.Eq(int64(880), oldMinimum)

	newMinimum, err := lo.GetOrder(state.newID).MinimumUserOutput(1000)
	h.Ok(err == nil, "new zero-slippage order has a valid minimum")
	h.Eq(int64(1100), newMinimum)

	beforeOutput := bar.BalanceOf(slippageOwner)
	actualInput, actualOutput := lo.ExecuteOrder(cross(cur), state.oldID, 1000, slippageInput+":"+slippageOutput+":500", "100")
	h.Eq(int64(1000), actualInput)
	h.Ok(actualOutput >= oldMinimum && actualOutput < newMinimum, "existing order still fills at its original slippage")
	h.Eq(beforeOutput+actualOutput, bar.BalanceOf(slippageOwner))
	h.Eq(true, lo.GetOrder(state.oldID) == nil)
	h.Info("Existing order settles using its original minimum")
	h.Detail("existing owner-net minimum", oldMinimum)
	h.Detail("new owner-net minimum", newMinimum)
	h.Detail("actual input", actualInput)
	h.Detail("output meets original minimum", actualOutput >= oldMinimum)
	h.Detail("output below zero-slippage minimum", actualOutput < newMinimum)
	h.Detail("owner receives fill output", bar.BalanceOf(slippageOwner)-beforeOutput == actualOutput)
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), state.newID))
	h.Info("Owner cancels the unfilled zero-slippage order and recovers 1000 input units")
	println()
}

func checkSlippagePolicyBoundaries(cur realm, state *slippagePolicyState) {
	println("[SCENARIO] 5. A 100% cap accepts the boundary; diagnostics preserve fractional percentages")
	testing.SetRealm(testing.NewUserRealm(slippageAdmin))
	lo.SetMaxSlippageBps(cross(cur), 10000)
	testing.SetRealm(testing.NewUserRealm(slippageOwner))

	boundaryID := lo.CreateOrder(cross(cur), slippageInput, slippageOutput, 1000, 1100, 10000, state.expiresAt)
	h.Eq(int64(10000), lo.GetOrder(boundaryID).SlippageBps())
	h.Info("Owner creates an order at the 100% boundary")
	h.Detail("order ID", boundaryID)
	h.Detail("order slippage bps", lo.GetOrder(boundaryID).SlippageBps())
	h.Eq(int64(1000), lo.CancelOrder(cross(cur), boundaryID))

	for _, diagnostic := range []struct {
		cap     int64
		message string
	}{
		{cap: 1, message: "max 0.01% (1 bps), got -1 bps"},
		{cap: 2001, message: "max 20.01% (2001 bps), got -1 bps"},
		{cap: 9999, message: "max 99.99% (9999 bps), got -1 bps"},
		{cap: 10000, message: "max 100.00% (10000 bps), got -1 bps"},
	} {
		testing.SetRealm(testing.NewUserRealm(slippageAdmin))
		lo.SetMaxSlippageBps(cross(cur), diagnostic.cap)
		testing.SetRealm(testing.NewUserRealm(slippageOwner))
		h.Detail("maximum slippage bps", lo.GetConfig().MaxSlippageBps())
		h.Aborts(0, cur, diagnostic.message, func() {
			lo.CreateOrder(cross(cur), slippageInput, slippageOutput, 1000, 1100, -1, state.expiresAt)
		})
	}

	println()
}

// Output:
// [SCENARIO] 1. The default 10% cap rejects higher slippage and owner configuration changes
// [INFO] Initial slippage policy
//     maximum slippage bps: 1000
// [EXPECT] reverted with "max 10.00% (1000 bps), got 1001 bps"
// [EXPECT] reverted with "unauthorized"
//
// [SCENARIO] 2. Admin raises the cap to 20%; invalid requests preserve policy and escrow
// [INFO] Admin updates the cap
//     maximum slippage bps: 2000
//     rejected cap bps: -1
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-021]"
//     rejected cap bps: 10001
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-021]"
// [EXPECT] reverted with "max 20.00% (2000 bps), got 2001 bps"
// [INFO] Rejected creation preserves owner funds and approval
//     owner input delta: 0
//     allowance delta: 0
// [INFO] Owner creates an order at the raised cap without consuming an ID on rejection
//     order ID: 1
//     order slippage bps: 2000
//
// [SCENARIO] 3. Governance lowers the cap to zero; an upgrade preserves existing order terms
// [INFO] Policy and existing terms after upgrade
//     implementation: gno.land/r/gnoswap/order/limit/impl/v1
//     maximum slippage bps: 0
//     existing order slippage bps: 2000
// [EXPECT] reverted with "max 0.00% (0 bps), got 1 bps"
// [INFO] Only zero-slippage terms are accepted for the new order
//     order ID: 2
//     order slippage bps: 0
//
// [SCENARIO] 4. The existing 20% order still fills below the new order's zero-slippage minimum
// [INFO] Existing order settles using its original minimum
//     existing owner-net minimum: 880
//     new owner-net minimum: 1100
//     actual input: 1000
//     output meets original minimum: true
//     output below zero-slippage minimum: true
//     owner receives fill output: true
// [INFO] Owner cancels the unfilled zero-slippage order and recovers 1000 input units
//
// [SCENARIO] 5. A 100% cap accepts the boundary; diagnostics preserve fractional percentages
// [INFO] Owner creates an order at the 100% boundary
//     order ID: 3
//     order slippage bps: 10000
//     maximum slippage bps: 1
// [EXPECT] reverted with "max 0.01% (1 bps), got -1 bps"
//     maximum slippage bps: 2001
// [EXPECT] reverted with "max 20.01% (2001 bps), got -1 bps"
//     maximum slippage bps: 9999
// [EXPECT] reverted with "max 99.99% (9999 bps), got -1 bps"
//     maximum slippage bps: 10000
// [EXPECT] reverted with "max 100.00% (10000 bps), got -1 bps"
//
// [SCENARIO] done
