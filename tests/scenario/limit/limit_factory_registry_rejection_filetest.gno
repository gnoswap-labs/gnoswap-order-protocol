// PKGPATH: gno.land/r/demo/main

package main

import (
	h "gno.land/r/gnoswap/scenario/order/limit/harness"
	"testing"
	"time"

	"gno.land/p/nt/grc20/v0"
	testutils "gno.land/p/nt/testutils/v0"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/rbac/v1"

	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	registryTestAmount int64 = 1000
)

func main(cur realm) {
	owner := testutils.TestAddress("registry-owner")
	ownerRealm := testing.NewUserRealm(owner)
	inputToken, inputLedger := grc20.NewToken("Registry Alpha", "RGALPHA", 6, 0, cur)
	inputKey := grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger := grc20.NewToken("Registry Beta", "RGBETA", 6, 1, cur)
	outputKey := grc20reg.Register(cross(cur), outputToken, "")

	registryMustMint(inputLedger, owner, 30_000_000)
	registryMustMint(outputLedger, owner, 30_000_000)

	println("[SCENARIO] 1. Prepare registered factory tokens and owner allowances")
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

	h.Info("registered factory-token baseline", "input_token", inputKey, "output_token", outputKey, "test_amount", registryTestAmount, "owner_input_balance", inputToken.BalanceOf(owner), "owner_output_balance", outputToken.BalanceOf(owner), "input_escrow", inputToken.BalanceOf(lo.Address()), "output_escrow", outputToken.BalanceOf(lo.Address()), "owner_input_allowance", inputToken.Allowance(owner, lo.Address()), "owner_output_allowance", outputToken.Allowance(owner, lo.Address()))
	println("[SCENARIO] 2. Reject malformed, unregistered, and non-token order keys")
	h.Info("reject realm path as input", "input_key", "gno.land/r/demo/main", "output_key", outputKey)
	assertInvalidRegistryOrderNoEffects(
		cur, "gno.land/r/demo/main", outputKey, "[GNOSWAP-ORDER-LIMIT-001]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	h.Info("reject address-shaped output key", "input_key", inputKey, "output_key", "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	assertInvalidRegistryOrderNoEffects(
		cur, inputKey, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", "[GNOSWAP-ORDER-LIMIT-002]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	h.Info("reject unregistered input token", "input_key", "gno.land/r/demo/main.UNREGISTERED", "output_key", outputKey)
	assertInvalidRegistryOrderNoEffects(
		cur, "gno.land/r/demo/main.UNREGISTERED", outputKey, "[GNOSWAP-ORDER-LIMIT-001]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	h.Info("reject unregistered output token", "input_key", inputKey, "output_key", "gno.land/r/demo/main.UNREGISTERED")
	assertInvalidRegistryOrderNoEffects(
		cur, inputKey, "gno.land/r/demo/main.UNREGISTERED", "[GNOSWAP-ORDER-LIMIT-002]",
		inputToken, outputToken, owner, inputBalanceBefore, outputBalanceBefore,
		inputEscrowBefore, outputEscrowBefore, inputAllowanceBefore,
		outputAllowanceBefore, expiresAt,
	)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	println("[SCENARIO] 3. Confirm every rejection leaves owner funds and indexes unchanged")
	h.Info("factory-token registry rejections left balances and indexes unchanged", "owner_input_debit", inputBalanceBefore-inputToken.BalanceOf(owner), "owner_output_delta", outputToken.BalanceOf(owner)-outputBalanceBefore, "input_escrow_delta", inputToken.BalanceOf(lo.Address())-inputEscrowBefore, "output_escrow_delta", outputToken.BalanceOf(lo.Address())-outputEscrowBefore, "input_allowance", inputToken.Allowance(owner, lo.Address()), "output_allowance", outputToken.Allowance(owner, lo.Address()), "live_global_index", lo.GetOrders().Size(), "live_owner_index", lo.GetOrdersByOwner().Size())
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
	h.Aborts(0, cur, code, func() {
		lo.CreateOrder(cross(cur), inputKey, outputKey, registryTestAmount, 900, 0, expiresAt)
	})
	h.Eq(inputBalance, inputToken.BalanceOf(owner))
	h.Eq(outputBalance, outputToken.BalanceOf(owner))
	h.Eq(inputEscrow, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrow, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputAllowance, inputToken.Allowance(owner, lo.Address()))
	h.Eq(outputAllowance, outputToken.Allowance(owner, lo.Address()))
	h.Eq(true, lo.GetOrder(1) == nil)
	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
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

// Output:
// [SCENARIO] 1. Prepare registered factory tokens and owner allowances
// [INFO] registered factory-token baseline input_token=gno.land/r/demo/main.RGALPHA output_token=gno.land/r/demo/main.RGBETA test_amount=1000 owner_input_balance=30000000 owner_output_balance=30000000 input_escrow=0 output_escrow=0 owner_input_allowance=1000 owner_output_allowance=1000
// [SCENARIO] 2. Reject malformed, unregistered, and non-token order keys
// [INFO] reject realm path as input input_key=gno.land/r/demo/main output_key=gno.land/r/demo/main.RGBETA
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-001]"
// [INFO] reject address-shaped output key input_key=gno.land/r/demo/main.RGALPHA output_key=g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-002]"
// [INFO] reject unregistered input token input_key=gno.land/r/demo/main.UNREGISTERED output_key=gno.land/r/demo/main.RGBETA
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-001]"
// [INFO] reject unregistered output token input_key=gno.land/r/demo/main.RGALPHA output_key=gno.land/r/demo/main.UNREGISTERED
// [EXPECT] abort contains="[GNOSWAP-ORDER-LIMIT-002]"
// [SCENARIO] 3. Confirm every rejection leaves owner funds and indexes unchanged
// [INFO] factory-token registry rejections left balances and indexes unchanged owner_input_debit=0 owner_output_delta=0 input_escrow_delta=0 output_escrow_delta=0 input_allowance=1000 output_allowance=1000 live_global_index=0 live_owner_index=0
