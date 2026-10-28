// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"
	_ "gno.land/r/gnoswap/router/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/keeper"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/position"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	slippageReverseFeeTier uint32 = 500
	slippageReverseApprove int64  = 9223372036854775806
	slippageReverseFeeBps  int64  = 50
)

var (
	slippageReverseAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	slippageReverseAdminRealm  = testing.NewUserRealm(slippageReverseAdminAddr)
	slippageReversePoolAddr    = access.MustGetAddress(prbac.ROLE_POOL.String())
	slippageReverseOwnerAddr   = testutils.TestAddress("slippage-alice")
	slippageReverseOwnerRealm  = testing.NewUserRealm(slippageReverseOwnerAddr)
	slippageReverseKeeperAddr  = testutils.TestAddress("slippage-keeper")
	slippageReverseKeeperRealm = testing.NewUserRealm(slippageReverseKeeperAddr)
	slippageReverseDevopsAddr  = access.MustGetAddress(prbac.ROLE_DEVOPS.String())
	slippageReverseFeeAddr     = access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	slippageReverseFooPath     = "gno.land/r/onbloc/foo.FOO"
	slippageReverseBarPath     = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	testing.SetRealm(slippageReverseAdminRealm)
	h.CreatePool(0, cur, slippageReverseFeeTier)
	h.Fund(0, cur, slippageReverseFooPath, slippageReverseOwnerAddr, 5_000_000_000)
	h.Fund(0, cur, slippageReverseBarPath, slippageReverseOwnerAddr, 5_000_000_000)
	testing.SetRealm(slippageReverseOwnerRealm)
	foo.Approve(cross(cur), slippageReversePoolAddr, slippageReverseApprove)
	bar.Approve(cross(cur), slippageReversePoolAddr, slippageReverseApprove)
	position.Mint(
		cross(cur), slippageReverseBarPath, slippageReverseFooPath, slippageReverseFeeTier,
		-50000, 50000, "10000000", "10000000", "0", "0",
		time.Now().Unix()+3600, slippageReverseOwnerAddr, "",
	)
	testing.SetRealm(slippageReverseAdminRealm)
	keeper.GrantRole(cross(cur), keeper.LimitKeeperRole, slippageReverseKeeperAddr)
	println("[SCENARIO] Reverse slippage minimum accounts for the Limit execution fee")

	testing.SetRealm(slippageReverseOwnerRealm)
	foo.Approve(cross(cur), lo.Address(), slippageReverseApprove)
	bar.Approve(cross(cur), lo.Address(), slippageReverseApprove)

	ownerFooBefore := foo.BalanceOf(slippageReverseOwnerAddr)
	ownerBarBefore := bar.BalanceOf(slippageReverseOwnerAddr)
	devopsFooBefore := foo.BalanceOf(slippageReverseDevopsAddr)
	keeperFooBefore := foo.BalanceOf(slippageReverseKeeperAddr)
	barEscrowBefore := bar.BalanceOf(lo.Address())
	protocolFeeFooBefore := foo.BalanceOf(slippageReverseFeeAddr)
	protocolFeeAccountingFooBefore := slippageReverseFeeAccrued(slippageReverseFooPath)
	fooEscrowBefore := foo.BalanceOf(lo.Address())
	reverseOrderID := lo.CreateOrder(
		cross(cur), slippageReverseBarPath, slippageReverseFooPath,
		1000, 900, 100, time.Now().Unix()+86400,
	)
	reverseOrderSnapshot := *lo.GetOrder(reverseOrderID)
	h.Eq(plimit.OrderStatusOpen, reverseOrderSnapshot.Status(time.Now().Unix()))
	h.Eq(uint64(1), reverseOrderID)
	h.Eq(ownerBarBefore-1000, bar.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(ownerFooBefore, foo.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(barEscrowBefore+1000, bar.BalanceOf(lo.Address()))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))

	reverseRouteArr := slippageReverseBarPath + ":" + slippageReverseFooPath + ":500"

	testing.SetRealm(slippageReverseKeeperRealm)

	reverseInput, reverseRouterOutput := lo.ExecuteOrder(cross(cur), reverseOrderID, 1000, reverseRouteArr, "100")
	h.Eq(int64(1000), reverseInput)

	reverseFee := h.FeeFor(reverseRouterOutput, slippageReverseFeeBps)
	reverseOwnerNet := reverseRouterOutput - reverseFee
	h.Ok(reverseOwnerNet >= 891, "reverse-direction owner output must meet the 891 slippage-adjusted minimum")
	h.Eq(ownerFooBefore+reverseOwnerNet, foo.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(ownerBarBefore-1000, bar.BalanceOf(slippageReverseOwnerAddr))
	h.Eq(devopsFooBefore, foo.BalanceOf(slippageReverseDevopsAddr))
	h.Eq(keeperFooBefore, foo.BalanceOf(slippageReverseKeeperAddr))
	h.Ok(foo.BalanceOf(slippageReverseFeeAddr)-protocolFeeFooBefore >= reverseFee, "protocol_fee must receive the reverse Limit execution fee")
	h.Ok(slippageReverseFeeAccrued(slippageReverseFooPath)-protocolFeeAccountingFooBefore >= reverseFee, "protocol_fee must account for the reverse Limit execution fee")
	h.Eq(int64(0), foo.Allowance(lo.Address(), slippageReverseFeeAddr))
	h.Eq(int64(0), lo.GetPendingProtocolFeeAmount(slippageReverseFooPath))
	h.Eq(fooEscrowBefore, foo.BalanceOf(lo.Address()))
	h.Eq(barEscrowBefore, bar.BalanceOf(lo.Address()))
	h.Eq(int64(50), reverseOrderSnapshot.ExecutionFeeBps())
	h.Eq(int64(1000), reverseOrderSnapshot.RemainingInput())
	h.Eq(int64(0), reverseOrderSnapshot.FilledInput())
	h.Eq(true, lo.GetOrder(reverseOrderID) == nil)
	h.Eq(false, lo.GetOrders().Has(plimit.OrderKey(reverseOrderID)))
	h.Eq(false, lo.GetOrdersByOwner().Has(plimit.OwnerOrderKey(slippageReverseOwnerAddr, reverseOrderID)))
	println("[EXPECTED] reverse owner-net output", reverseOwnerNet, "minimum", int64(891), "fee", reverseFee, "router output", reverseRouterOutput)
}

func slippageReverseFeeAccrued(tokenPath string) int64 {
	return pf.GetAccuTransferToDevOpsByTokenPath(tokenPath) +
		pf.GetAccuTransferToGovStakerByTokenPath(tokenPath)
}

// Output:
// [SCENARIO] Reverse slippage minimum accounts for the Limit execution fee
// [EXPECTED] reverse owner-net output 993 minimum 891 fee 4 router output 997
