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
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"
)

const maxApprove int64 = 9223372036854775806

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	aliceAddr    = testutils.TestAddress("create-alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("create-bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	println("[SCENARIO] Order creation escrows principal and returns isolated order/config snapshots")

	testing.SetRealm(adminRealm)
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	h.Eq(int64(300), lo.GetConfig().MinOrderDuration())
	h.Eq(int64(2592000), lo.GetConfig().MaxOrderDuration())
	lo.SetExecutionFeeRate(cross(cur), 0)
	h.Eq(int64(0), lo.GetConfig().ExecutionFeeRate())
	lo.SetExecutionFeeRate(cross(cur), 1000)
	h.Eq(int64(1000), lo.GetConfig().ExecutionFeeRate())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-023]", func() {
		lo.SetExecutionFeeRate(cross(cur), 1001)
	})
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-023]", func() {
		lo.SetExecutionFeeRate(cross(cur), -1)
	})
	h.Eq(int64(1000), lo.GetConfig().ExecutionFeeRate())
	lo.SetExecutionFeeRate(cross(cur), 15)
	foo.Transfer(cross(cur), aliceAddr, 5000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	h.Eq(uint64(1), orderID)
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	createdOrder := lo.GetOrder(orderID)
	h.Eq(int64(1000), createdOrder.MakingAmount())
	h.Eq(int64(900), createdOrder.TakingAmount())
	h.Eq(int64(0), createdOrder.SlippageBps())
	h.Eq(fooPath, createdOrder.TokenIn())
	h.Eq(barPath, createdOrder.TokenOut())
	h.Eq(int64(15), createdOrder.ExecutionFeeRate())
	h.Eq(plimit.OrderStatusOpen, createdOrder.Status(time.Now().Unix()))
	h.Eq(true, createdOrder.IsActive(time.Now().Unix()))
	detachedOrder := *createdOrder
	h.Eq(int64(1000), detachedOrder.RefundInput())
	h.Eq(int64(1000), detachedOrder.RefundedInput())
	h.Eq(int64(0), createdOrder.RefundedInput())
	h.Eq(int64(0), lo.GetOrder(orderID).RefundedInput())
	println("[INFO] created order:", orderID, "input debited:", aliceFooBefore-foo.BalanceOf(aliceAddr), "input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore, "status:", createdOrder.Status(time.Now().Unix()))

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	h.Ok(returnedConfig.SetExecutionFeeRate(returnedConfig.ExecutionFeeRate()+1) == nil, "returned config copy accepts a valid execution fee rate")
	h.Eq(configSnapshot, *lo.GetConfig())

	testing.SetRealm(bobRealm)
	h.Aborts(0, cur, "", func() {
		lo.SetExecutionFeeRate(cross(cur), 25)
	})
	h.Eq(int64(15), lo.GetConfig().ExecutionFeeRate())
	h.Aborts(0, cur, "[GNOSWAP-ORDER-LIMIT-017]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	h.PrincipalEscrow(aliceFooBefore, foo.BalanceOf(aliceAddr), inputEscrowBefore, foo.BalanceOf(lo.Address()), 1000, 1000)
	h.Eq(int64(0), lo.GetOrder(orderID).FilledInput())
	h.Eq(1, lo.GetOrders().Size())
	h.Eq(1, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] unauthorized config change and owner refund denied; filled", lo.GetOrder(orderID).FilledInput(), "input escrow", foo.BalanceOf(lo.Address())-inputEscrowBefore, "owner input debit", aliceFooBefore-foo.BalanceOf(aliceAddr))

	println("[RESULT] order remains indexed:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input debit:", aliceFooBefore-foo.BalanceOf(aliceAddr), "principal escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore)
}

// Output:
// [SCENARIO] Order creation escrows principal and returns isolated order/config snapshots
// [INFO] created order: 1 input debited: 1000 input escrow: 1000 status: OPEN
// [EXPECTED] unauthorized config change and owner refund denied; filled 0 input escrow 1000 owner input debit 1000
// [RESULT] order remains indexed: 1 1 owner input debit: 1000 principal escrow: 1000
