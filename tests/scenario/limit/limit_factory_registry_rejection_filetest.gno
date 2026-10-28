// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"
	"time"

	"gno.land/p/nt/grc20/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/rbac/v1"

	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	registryTestAmount int64 = 1000
)

var registryTest = &testing.T{}

func main(cur realm) {
	owner := testutils.TestAddress("registry-owner")
	ownerRealm := testing.NewUserRealm(owner)
	inputToken, inputLedger := grc20.NewToken("Registry Alpha", "RGALPHA", 6, 0, cur)
	inputKey := grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger := grc20.NewToken("Registry Beta", "RGBETA", 6, 1, cur)
	outputKey := grc20reg.Register(cross(cur), outputToken, "")

	registryMustMint(inputLedger, owner, 30_000_000)
	registryMustMint(outputLedger, owner, 30_000_000)

	println("[SCENARIO] Factory-token registry rejects invalid Limit order keys without effects")
	testing.SetRealm(ownerRealm)
	registryApprove(cross(cur), inputLedger, lo.Address(), registryTestAmount)
	registryApprove(cross(cur), outputLedger, lo.Address(), registryTestAmount)

	inputBalanceBefore := inputToken.BalanceOf(owner)
	outputBalanceBefore := outputToken.BalanceOf(owner)
	inputEscrowBefore := inputToken.BalanceOf(lo.Address())
	outputEscrowBefore := outputToken.BalanceOf(lo.Address())
	inputAllowanceBefore := inputToken.Allowance(owner, lo.Address())
	outputAllowanceBefore := outputToken.Allowance(owner, lo.Address())
	expiresAt := time.Now().Unix() + 86400

	assertInvalidRegistryOrderNoEffects(
		cur, "gno.land/r/demo/main", outputKey, "[GNOSWAP-ORDER-LIMIT-001]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	assertInvalidRegistryOrderNoEffects(
		cur, inputKey, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", "[GNOSWAP-ORDER-LIMIT-002]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	assertInvalidRegistryOrderNoEffects(
		cur, "gno.land/r/demo/main.UNREGISTERED", outputKey, "[GNOSWAP-ORDER-LIMIT-001]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	assertInvalidRegistryOrderNoEffects(
		cur, inputKey, "gno.land/r/demo/main.UNREGISTERED", "[GNOSWAP-ORDER-LIMIT-002]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
	println("[RESULT] registry rejection kept owner input debit", inputBalanceBefore-inputToken.BalanceOf(owner), "input escrow delta", inputToken.BalanceOf(lo.Address())-inputEscrowBefore, "live indexes", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size())
}

func assertInvalidRegistryOrderNoEffects(
	cur realm,
	inputKey, outputKey, code string,
	inputToken, outputToken *grc20.Token,
	owner address,
	inputBalance, outputBalance, inputEscrow, outputEscrow int64,
	inputAllowance, outputAllowance int64,
	expiresAt int64,
) {
	registryAborts(cur, code, func() {
		lo.CreateOrder(cross(cur), inputKey, outputKey, registryTestAmount, 900, 0, expiresAt)
	})
	eq(inputBalance, inputToken.BalanceOf(owner))
	eq(outputBalance, outputToken.BalanceOf(owner))
	eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	eq(inputAllowance, inputToken.Allowance(owner, lo.Address()))
	eq(outputAllowance, outputToken.Allowance(owner, lo.Address()))
	eq(true, lo.GetOrder(1) == nil)
	eq(0, lo.GetOrders().Size())
	eq(0, lo.GetOrdersByOwner().Size())
}

func registryMustMint(ledger *grc20.PrivateLedger, owner address, amount int64) {
	if err := ledger.Mint(owner, amount); err != nil {
		panic(err.Error())
	}
}

func registryApprove(cur realm, ledger *grc20.PrivateLedger, spender address, amount int64) {
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err.Error())
	}
}

func registryAborts(cur realm, code string, fn func()) {
	if !uassert.AbortsContains(registryTest, cur, code, fn) {
		panic("expected abort " + code)
	}
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Output:
// [SCENARIO] Factory-token registry rejects invalid Limit order keys without effects
// [RESULT] registry rejection kept owner input debit 0 input escrow delta 0 live indexes 0 0
