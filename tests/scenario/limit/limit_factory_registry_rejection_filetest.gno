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

var (
	owner                 address
	inputToken            *grc20.Token
	outputToken           *grc20.Token
	inputLedger           *grc20.PrivateLedger
	outputLedger          *grc20.PrivateLedger
	inputKey              string
	outputKey             string
	inputBalanceBefore    int64
	outputBalanceBefore   int64
	inputEscrowBefore     int64
	outputEscrowBefore    int64
	inputAllowanceBefore  int64
	outputAllowanceBefore int64
	expiresAt             int64
)

func main(cur realm) {
	setupRegistryTokens(cur)
	prepareRegisteredTokens(cur)
	rejectRegistryKeys(cur)
	verifyRegistryRejections()

	println("[SCENARIO] done")
}

func setupRegistryTokens(cur realm) {
	owner = testutils.TestAddress("registry-owner")
	h.RegisterName(owner, "owner")

	inputToken, inputLedger = grc20.NewToken("Registry Alpha", "RGALPHA", 6, 0, cur)
	inputKey = grc20reg.Register(cross(cur), inputToken, "")
	outputToken, outputLedger = grc20.NewToken("Registry Beta", "RGBETA", 6, 1, cur)
	outputKey = grc20reg.Register(cross(cur), outputToken, "")

	registryMustMint(inputLedger, owner, 30_000_000)
	registryMustMint(outputLedger, owner, 30_000_000)

	println()
}

func prepareRegisteredTokens(cur realm) {
	println("[SCENARIO] 1. Prepare registered factory tokens and owner allowances")

	testing.SetRealm(testing.NewUserRealm(owner))
	registryApprove(cross(cur), inputLedger, lo.Address(), registryTestAmount)
	registryApprove(cross(cur), outputLedger, lo.Address(), registryTestAmount)

	inputBalanceBefore = inputToken.BalanceOf(owner)
	outputBalanceBefore = outputToken.BalanceOf(owner)
	inputEscrowBefore = inputToken.BalanceOf(lo.Address())
	outputEscrowBefore = outputToken.BalanceOf(lo.Address())
	inputAllowanceBefore = inputToken.Allowance(owner, lo.Address())
	outputAllowanceBefore = outputToken.Allowance(owner, lo.Address())
	expiresAt = time.Now().Unix() + 86400

	h.Info("registered factory-token baseline")
	h.Detail("tokens", inputKey+" -> "+outputKey)
	h.Detail("test amount", registryTestAmount)
	h.Detail("owner input balance", inputBalanceBefore)
	h.Detail("owner output balance", outputBalanceBefore)
	h.Detail("input escrow", inputEscrowBefore)
	h.Detail("output escrow", outputEscrowBefore)
	h.Detail("input allowance", inputAllowanceBefore)
	h.Detail("output allowance", outputAllowanceBefore)

	println()
}

func rejectRegistryKeys(cur realm) {
	println("[SCENARIO] 2. Reject malformed, unregistered, and non-token order keys")

	rejectRegistryKey(
		cur, "reject realm path as input", "gno.land/r/demo/main", outputKey,
		"[GNOSWAP-ORDER-LIMIT-001]",
	)
	rejectRegistryKey(
		cur, "reject address-shaped output key", inputKey, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5",
		"[GNOSWAP-ORDER-LIMIT-002]",
	)
	rejectRegistryKey(
		cur, "reject unregistered input token", "gno.land/r/demo/main.UNREGISTERED", outputKey,
		"[GNOSWAP-ORDER-LIMIT-001]",
	)
	rejectRegistryKey(
		cur, "reject unregistered output token", inputKey, "gno.land/r/demo/main.UNREGISTERED",
		"[GNOSWAP-ORDER-LIMIT-002]",
	)

	println()
}

func verifyRegistryRejections() {
	println("[SCENARIO] 3. Confirm every rejection leaves owner funds and indexes unchanged")

	h.Eq(0, lo.GetOrders().Size())
	h.Eq(0, lo.GetOrdersByOwner().Size())
	h.Info("factory-token registry rejections left balances, allowances, and indexes unchanged")
	h.Detail("owner input debit", inputBalanceBefore-inputToken.BalanceOf(owner))
	h.Detail("owner output delta", outputToken.BalanceOf(owner)-outputBalanceBefore)
	h.Detail("input escrow delta", inputToken.BalanceOf(lo.Address())-inputEscrowBefore)
	h.Detail("output escrow delta", outputToken.BalanceOf(lo.Address())-outputEscrowBefore)
	h.Detail("input allowance", inputToken.Allowance(owner, lo.Address()))
	h.Detail("output allowance", outputToken.Allowance(owner, lo.Address()))
	h.Detail("global index size", lo.GetOrders().Size())
	h.Detail("owner index size", lo.GetOrdersByOwner().Size())

	println()
}

func rejectRegistryKey(cur realm, description, inputKey, outputKey, code string) {
	h.Info(description)
	h.Detail("input key", inputKey)
	h.Detail("output key", outputKey)
	assertInvalidRegistryOrderNoEffects(cur, inputKey, outputKey, code)
}

func assertInvalidRegistryOrderNoEffects(cur realm, inputKey, outputKey, code string) {
	h.Aborts(0, cur, code, func() {
		lo.CreateOrder(cross(cur), inputKey, outputKey, registryTestAmount, 900, 0, expiresAt, inputKey)
	})
	h.Eq(inputBalanceBefore, inputToken.BalanceOf(owner))
	h.Eq(outputBalanceBefore, outputToken.BalanceOf(owner))
	h.Eq(inputEscrowBefore, inputToken.BalanceOf(lo.Address()))
	h.Eq(outputEscrowBefore, outputToken.BalanceOf(lo.Address()))
	h.Eq(inputAllowanceBefore, inputToken.Allowance(owner, lo.Address()))
	h.Eq(outputAllowanceBefore, outputToken.Allowance(owner, lo.Address()))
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
//
// [SCENARIO] 1. Prepare registered factory tokens and owner allowances
// [INFO] registered factory-token baseline
//     tokens  : gno.land/r/demo/main.RGALPHA -> gno.land/r/demo/main.RGBETA
//     test amount: 1000
//     owner input balance: 30000000
//     owner output balance: 30000000
//     input escrow: 0
//     output escrow: 0
//     input allowance: 1000
//     output allowance: 1000
//
// [SCENARIO] 2. Reject malformed, unregistered, and non-token order keys
// [INFO] reject realm path as input
//     input key: gno.land/r/demo/main
//     output key: gno.land/r/demo/main.RGBETA
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-001]"
// [INFO] reject address-shaped output key
//     input key: gno.land/r/demo/main.RGALPHA
//     output key: g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-002]"
// [INFO] reject unregistered input token
//     input key: gno.land/r/demo/main.UNREGISTERED
//     output key: gno.land/r/demo/main.RGBETA
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-001]"
// [INFO] reject unregistered output token
//     input key: gno.land/r/demo/main.RGALPHA
//     output key: gno.land/r/demo/main.UNREGISTERED
// [EXPECT] reverted with "[GNOSWAP-ORDER-LIMIT-002]"
//
// [SCENARIO] 3. Confirm every rejection leaves owner funds and indexes unchanged
// [INFO] factory-token registry rejections left balances, allowances, and indexes unchanged
//     owner input debit: 0
//     owner output delta: 0
//     input escrow delta: 0
//     output escrow delta: 0
//     input allowance: 1000
//     output allowance: 1000
//     global index size: 0
//     owner index size: 0
//
// [SCENARIO] done
