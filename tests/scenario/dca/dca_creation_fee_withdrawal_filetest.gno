// PKGPATH: gno.land/r/demo/main

// DCA order - creation fee withdrawal accounting. Fees prepaid in FOO and
// BAR (orders in both directions) are tracked per token apart from order
// escrow. WithdrawCreationFee pays exactly the amount to the recipient,
// partially or fully, and lowers only the pending fee: invalid recipients
// (013), non-positive amounts (004), over-withdrawals (014), tokens with no
// fee (014), and non-admin callers are rejected with nothing moved, and
// orders keep executing and refunding in full afterwards.

package main

import (
	"testing"

	dca "gno.land/r/gnoswap/order/dca"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
)

var (
	fooBar = h.FooBar(h.Minute)
	barFoo = h.BarFoo(h.Minute)
)

func main(cur realm) {
	testing.SetRealm(h.AdminRealm)
	h.Setup(0, cur)
	h.SetCreationFeeRate(0, cur, 1000) // the 10% cap

	println("[SCENARIO] 1. Orders in both directions prepay the creation fee in their input token")

	alice, bob, treasury := h.User("alice"), h.User("bob"), h.User("treasury")
	testing.SetRealm(alice)

	aliceOrder := h.Create(0, cur, h.FooPath, h.BarPath, h.Minute, 0, 1001, 3) // 3003 -> fee 301 (rounded up)

	testing.SetRealm(bob)

	bobOrder := h.Create(0, cur, h.BarPath, h.FooPath, h.Minute, 0, 2000, 2) // 4000 -> fee 400
	h.Eq(int64(301), dca.GetPendingCreationFeeAmount(h.FooPath))
	h.Eq(int64(400), dca.GetPendingCreationFeeAmount(h.BarPath))
	h.Eq(int64(3003+301), h.Escrow(h.FooPath))
	h.Eq(int64(4000+400), h.Escrow(h.BarPath))

	println("[SCENARIO] 2. Invalid withdrawals are rejected and move nothing")
	testing.SetRealm(alice)
	h.Aborts("unauthorized", func() { dca.WithdrawCreationFee(cross(cur), h.FooPath, alice.Address(), 1) })
	testing.SetRealm(h.AdminRealm)
	h.Aborts("[GNOSWAP-ORDER-DCA-013]", func() { dca.WithdrawCreationFee(cross(cur), h.FooPath, dca.Address(), 1) })
	h.Aborts("[GNOSWAP-ORDER-DCA-013]", func() { dca.WithdrawCreationFee(cross(cur), h.FooPath, address("g1invalid"), 1) })
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.WithdrawCreationFee(cross(cur), h.FooPath, treasury.Address(), 0) })
	h.Aborts("[GNOSWAP-ORDER-DCA-004]", func() { dca.WithdrawCreationFee(cross(cur), h.FooPath, treasury.Address(), -5) })
	// The escrow holds 3304 FOO, but only 301 of it is creation fee.
	h.Aborts("[GNOSWAP-ORDER-DCA-014] insufficient pending creation fee || amount(302) > pendingAmount(301)", func() {
		dca.WithdrawCreationFee(cross(cur), h.FooPath, treasury.Address(), 302)
	})
	h.Aborts("[GNOSWAP-ORDER-DCA-014]", func() {
		dca.WithdrawCreationFee(cross(cur), "gno.land/r/onbloc/baz.BAZ", treasury.Address(), 1)
	})
	h.Eq(int64(0), h.BalanceOf(h.FooPath, treasury.Address()))
	h.CheckAll()

	println("[SCENARIO] 3. Partial withdrawal to a third-party recipient, then the rest")
	h.WithdrawCreationFee(0, cur, h.FooPath, treasury.Address(), 100)
	h.Eq(int64(100), h.BalanceOf(h.FooPath, treasury.Address()))
	h.Eq(int64(201), dca.GetPendingCreationFeeAmount(h.FooPath))
	h.WithdrawCreationFee(0, cur, h.BarPath, treasury.Address(), 400)
	h.Eq(int64(0), dca.GetPendingCreationFeeAmount(h.BarPath))
	h.Aborts("[GNOSWAP-ORDER-DCA-014]", func() { dca.WithdrawCreationFee(cross(cur), h.BarPath, treasury.Address(), 1) })

	println("[SCENARIO] 4. Orders still execute and refund in full: the escrow was never touched")
	h.SkipToNext(fooBar)
	testing.SetRealm(h.KeeperRealm)
	h.Execute(0, cur, fooBar)
	h.Execute(0, cur, barFoo)
	testing.SetRealm(alice)

	refund, _ := h.Cancel(0, cur, aliceOrder)
	h.Eq(int64(2002), refund)
	testing.SetRealm(bob)

	refund, _ = h.Cancel(0, cur, bobOrder)
	h.Eq(int64(2000), refund)

	println("[SCENARIO] 5. The remaining FOO fee withdraws exactly; nothing else is left but dust")
	testing.SetRealm(h.AdminRealm)
	h.WithdrawCreationFee(0, cur, h.FooPath, h.AdminAddr, 201)
	h.Eq(int64(301), h.WithdrawnCreationFees(h.FooPath))
	h.Eq(int64(400), h.WithdrawnCreationFees(h.BarPath))
	h.Ok(h.Escrow(h.FooPath) <= 1 && h.Escrow(h.BarPath) <= 1, "only rounding dust remains")
	println("[INFO] dust FOO", h.Escrow(h.FooPath), "BAR", h.Escrow(h.BarPath))

	println("[SCENARIO] done")
}

// Output:
// [SCENARIO] 1. Orders in both directions prepay the creation fee in their input token
// [SCENARIO] 2. Invalid withdrawals are rejected and move nothing
// [SCENARIO] 3. Partial withdrawal to a third-party recipient, then the rest
// [SCENARIO] 4. Orders still execute and refund in full: the escrow was never touched
// [SCENARIO] 5. The remaining FOO fee withdraws exactly; nothing else is left but dust
// [INFO] dust FOO 1 BAR 1
// [SCENARIO] done
