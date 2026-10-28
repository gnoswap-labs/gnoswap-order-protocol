// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/foo"
)

const maxApprove int64 = 9223372036854775806

var t = &testing.T{}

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
	foo.Transfer(cross(cur), aliceAddr, 5000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	inputEscrowBefore := foo.BalanceOf(lo.Address())
	orderID := lo.CreateOrder(cross(cur), fooPath, barPath, 1000, 900, 0, time.Now().Unix()+3600)

	eq(uint64(1), orderID)
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	createdOrder := lo.GetOrder(orderID)
	eq(int64(1000), createdOrder.MakingAmount())
	eq(int64(900), createdOrder.TakingAmount())
	eq(int64(0), createdOrder.SlippageBps())
	eq(fooPath, createdOrder.TokenIn())
	eq(barPath, createdOrder.TokenOut())
	eq(int64(50), createdOrder.ExecutionFeeBps())
	eq(plimit.OrderStatusOpen, createdOrder.Status(time.Now().Unix()))
	eq(true, createdOrder.IsActive(time.Now().Unix()))
	detachedOrder := *createdOrder
	eq(int64(1000), detachedOrder.RefundInput())
	eq(int64(1000), detachedOrder.RefundedInput())
	eq(int64(0), createdOrder.RefundedInput())
	eq(int64(0), lo.GetOrder(orderID).RefundedInput())
	println("[INFO] created order:", orderID, "input debited:", aliceFooBefore-foo.BalanceOf(aliceAddr), "input escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore, "status:", createdOrder.Status(time.Now().Unix()))

	configSnapshot := *lo.GetConfig()
	returnedConfig := lo.GetConfig()
	returnedConfig.SetExecutionFeeBps(returnedConfig.ExecutionFeeBps() + 1)
	eq(configSnapshot, *lo.GetConfig())

	testing.SetRealm(bobRealm)
	aborts(cur, "", func() {
		lo.SetExecutionFeeBps(cross(cur), 25)
	})
	eq(int64(50), lo.GetConfig().ExecutionFeeBps())
	aborts(cur, "[GNOSWAP-ORDER-LIMIT-017]", func() {
		lo.CancelOrder(cross(cur), orderID)
	})
	eq(aliceFooBefore-1000, foo.BalanceOf(aliceAddr))
	eq(inputEscrowBefore+1000, foo.BalanceOf(lo.Address()))
	eq(int64(0), lo.GetOrder(orderID).FilledInput())
	eq(1, lo.GetOrders().Size())
	eq(1, lo.GetOrdersByOwner().Size())
	println("[EXPECTED] unauthorized config change and owner refund denied; filled", lo.GetOrder(orderID).FilledInput(), "input escrow", foo.BalanceOf(lo.Address())-inputEscrowBefore, "owner input debit", aliceFooBefore-foo.BalanceOf(aliceAddr))

	println("[RESULT] order remains indexed:", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size(), "owner input debit:", aliceFooBefore-foo.BalanceOf(aliceAddr), "principal escrow:", foo.BalanceOf(lo.Address())-inputEscrowBefore)
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func aborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(t, cur, code, fn) {
		panic("expected abort " + code)
	}
}

// Output:
// [SCENARIO] Order creation escrows principal and returns isolated order/config snapshots
// [INFO] created order: 1 input debited: 1000 input escrow: 1000 status: OPEN
// [EXPECTED] unauthorized config change and owner refund denied; filled 0 input escrow 1000 owner input debit 1000
// [RESULT] order remains indexed: 1 1 owner input debit: 1000 principal escrow: 1000
