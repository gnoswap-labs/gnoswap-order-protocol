package harness

import (
	"strings"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	ufmt "gno.land/p/nt/ufmt/v0"

	prbac "gno.land/p/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/order/whitelist"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	rbac "gno.land/r/gnoswap/rbac/v1"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fooPath          = "gno.land/r/onbloc/foo.FOO"
	barPath          = "gno.land/r/onbloc/bar.BAR"
	maxApprove int64 = 9223372036854775806
)

func Eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func Ok(condition bool, message string) {
	if !condition {
		panic("assertion failed: " + message)
	}
}

func Aborts(_ int, _ realm, code string, fn func()) {
	if code == "" {
		panic("harness: Aborts requires a non-empty expected rejection message")
	}

	abortValue := revive(fn)
	if abortValue == nil {
		panic("harness: expected abort containing " + code + ", but call returned")
	}

	abortMessage := ufmt.Sprintf("%v", abortValue)
	// Gno runtime panics include this marker and are not contract rejections.
	if strings.Contains(abortMessage, "runtime error:") {
		panic(ufmt.Sprintf("harness: unexpected runtime failure while expecting abort containing %q: %s", code, abortMessage))
	}

	if !strings.Contains(abortMessage, code) {
		panic(ufmt.Sprintf("harness: expected abort containing %q, got %q", code, abortMessage))
	}

	Expect(ufmt.Sprintf("reverted with %q", code))
}

func FeeFor(cumulativeOutput, executionFeeRate int64) int64 {
	return cumulativeOutput * executionFeeRate / 10000
}

func CreatePool(_ int, rlm realm, fee uint32) {
	RegisterFeeCaller(0, rlm)

	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	gns.Approve(cross(rlm), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(rlm), barPath, fooPath, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	WhitelistPool(0, rlm, barPath, fooPath, fee)
}

// RegisterFeeCaller, called as admin, authorizes the Limit proxy to forward fees.
func RegisterFeeCaller(_ int, rlm realm) {
	if roleAddress, err := rbac.GetRoleAddress("order_limit"); err == nil {
		if roleAddress != lo.Address() {
			panic("order_limit role is not registered to the Limit proxy")
		}

		return
	}

	rbac.RegisterRole(cross(rlm), "order_limit", lo.Address())
}

// WhitelistPool records an existing direct pool through the shared order whitelist.
func WhitelistPool(_ int, rlm realm, token0, token1 string, fee uint32) {
	poolPath := pool.GetPoolPath(token0, token1, fee)
	if !whitelist.IsWhitelistedPool(whitelist.TargetLimit, poolPath) {
		whitelist.AddWhitelistedPool(cross(rlm), whitelist.TargetLimit, poolPath)
	}
}

func Fund(_ int, rlm realm, tokenPath string, to address, amount int64) {
	switch tokenPath {
	case fooPath:
		foo.Transfer(cross(rlm), to, amount)
	case barPath:
		bar.Transfer(cross(rlm), to, amount)
	default:
		panic("unsupported limit fixture token: " + tokenPath)
	}
}

func Mint(_ int, rlm realm, fee uint32, liquidity string) {
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	foo.Approve(cross(rlm), poolAddr, maxApprove)
	bar.Approve(cross(rlm), poolAddr, maxApprove)
	position.Mint(
		cross(rlm), barPath, fooPath, fee, -10000, 10000,
		liquidity, liquidity, "0", "0", time.Now().Unix()+3600,
		rlm.Address(), "",
	)
}

func PrincipalEscrow(ownerBefore, ownerAfter, escrowBefore, escrowAfter, principalDebit, remainingPrincipal int64) {
	Eq(ownerBefore-principalDebit, ownerAfter)
	Eq(escrowBefore+remainingPrincipal, escrowAfter)
}

func OrderIndexes(expectedPresent, globalPresent, ownerPresent bool) {
	Eq(expectedPresent, globalPresent)
	Eq(expectedPresent, ownerPresent)
}
