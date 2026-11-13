// PKGPATH: gno.land/r/demo/main

// DCA order - pool selection at execution time: the pair has a shallow
// 0.05% pool and a deep 0.3% pool. Rounds use the pool with the best quote
// (not the lowest fee), and the keeper quote matches the execution exactly.

package main

import (
	"strconv"
	"strings"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/dca/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	_ "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/order/whitelist"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	h "gno.land/r/gnoswap/scenario/order/dca/harness"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	fee3000    uint32 = 3000
	maxApprove int64  = 9223372036854775806
	minute     int64  = 60
)

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	poolAddr, _  = access.GetAddress(prbac.ROLE_POOL.String())
	lpAddr       = testutils.TestAddress("lp")
	lpRealm      = testing.NewUserRealm(lpAddr)
	aliceAddr    = testutils.TestAddress("alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	keeperAddr   = testutils.TestAddress("keeper")
	keeperRealm  = testing.NewUserRealm(keeperAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

var (
	groupID     = fooPath + ":" + barPath + ":60:0"
	shallowPool string
	deepPool    string
	quote       string
)

func main(cur realm) {
	setup(cur)
	rankPoolsByOutput()
	executeOnQuotedPool(cur)

	println("[SCENARIO] done")
}

func setup(cur realm) {
	// Rounds are restricted to DCA keepers from deployment.
	testing.SetRealm(adminRealm)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, keeperAddr)
	info("GrantRole DCAKeeperRole to keeper by admin")

	shallowPool = setupPool(cur, fee500, "100000") // low fee, thin liquidity
	deepPool = setupPool(cur, fee3000, "10000000") // higher fee, deep liquidity

	testing.SetRealm(adminRealm)
	// No fee, so the round output is the pool's quoted output.
	dca.SetExecutionFeeRate(cross(cur), 0)
	info("SetExecutionFeeRate 0 bps by admin")
	foo.Transfer(cross(cur), aliceAddr, 100_000)
	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), dca.Address(), 100_000)

	orderID := dca.CreateOrder(cross(cur), fooPath, barPath, minute, 0, 10_000, 5)

	info("CreateOrder by alice")
	detail("input", "FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 5 rounds")
	detail("order", ufmt.Sprintf("#%d in FOO>BAR:60:0, deposit 50000 FOO", orderID))
	skipToSlot(groupID)
	println()
}

func rankPoolsByOutput() {
	println("[SCENARIO] 1. The quote ranks pools by output, not by fee tier")

	quote = dca.GetExecutionQuote(groupID)
	eq(deepPool, field(quote, "selectedPool"))
	ok(strings.Contains(quote, `"poolPath":"`+shallowPool+`"`), quote)
	ok(strings.Contains(quote, `"poolPath":"`+deepPool+`"`), quote)
	ok(!strings.Contains(quote, `"eligible":false`), quote)

	info("GetExecutionQuote FOO>BAR:60:0")
	detail("round", "amountIn "+field(quote, "amountIn")+" FOO, executable")
	detail("pools", poolLabel(shallowPool)+" quotes "+candidateOut(quote, shallowPool)+" BAR, "+
		poolLabel(deepPool)+" quotes "+candidateOut(quote, deepPool)+" BAR")
	detail("selected", poolLabel(field(quote, "selectedPool"))+": swap out "+field(quote, "expectedAmountOut")+
		" BAR, execution fee "+field(quote, "expectedExecutionFeeAmount")+" BAR, orders receive "+field(quote, "expectedOrderAmountOut")+" BAR")

	println()
}

func executeOnQuotedPool(cur realm) {
	println("[SCENARIO] 2. ExecuteGroup uses the quoted pool and receives the quoted output")

	testing.SetRealm(keeperRealm)

	expected, _ := strconv.ParseInt(field(quote, "expectedAmountOut"), 10, 64)
	expectedOrderOut, _ := strconv.ParseInt(field(quote, "expectedOrderAmountOut"), 10, 64)
	in1, out1 := dca.ExecuteGroup(cross(cur), groupID, 10_000, expected, 0)
	eq(int64(10_000), in1)
	// Only the deep pool quoted this output (the shallow pool quotes less).
	eq(expectedOrderOut, out1) // the pool output, with no execution fee at rate 0

	info("ExecuteGroup FOO>BAR:60:0 by keeper")
	detail("input", ufmt.Sprintf("expectedAmountIn 10000, amountOutMin %d", expected))
	detail("result", ufmt.Sprintf("sold %d FOO, orders receive %d BAR, as quoted for %s", in1, out1, poolLabel(deepPool)))

	println()
}

// candidateOut returns the quoted output of a candidate pool.
func candidateOut(jsonText string, poolPath string) string {
	start := strings.Index(jsonText, `"poolPath":"`+poolPath+`"`)
	if start < 0 {
		panic("missing candidate " + poolPath + " in " + jsonText)
	}

	return field(jsonText[start:], "amountOut")
}

// poolLabel shortens a pool path: BAR/FOO fee <fee>.
func poolLabel(poolPath string) string {
	parts := strings.Split(poolPath, ":")
	if len(parts) != 3 {
		return poolPath
	}

	return parts[0][strings.LastIndex(parts[0], ".")+1:] + "/" + parts[1][strings.LastIndex(parts[1], ".")+1:] + " fee " + parts[2]
}

// info prints an action line, "[INFO] <text>".
func info(text string) {
	println("[INFO] " + text)
}

// detail prints an indented "<key>: <value>" line under an action.
func detail(key string, value string) {
	for len(key) < 8 {
		key += " "
	}

	println("    " + key + ": " + value)
}

// field extracts a string field from a flat JSON object.
func field(jsonText string, key string) string {
	marker := `"` + key + `":"`

	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}

	start += len(marker)

	return jsonText[start : start+strings.Index(jsonText[start:], `"`)]
}

// setupPool creates the BAR/FOO pool of a fee tier at tick 0, adds liquidity,
// and returns the pool path.
func setupPool(cur realm, fee uint32, liquidity string) string {
	testing.SetRealm(adminRealm)
	h.RegisterFeeCaller(0, cur)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	whitelist.AddWhitelistedPool(cross(cur), whitelist.TargetDCA, pool.GetPoolPath(barPath, fooPath, fee))
	dca.SetPairPriceLimit(cross(cur), fooPath, barPath, "1")
	dca.SetPairPriceLimit(cross(cur), barPath, fooPath, "1")
	// The loose limit sits far from every pool price: turn the deviation check off.
	dca.SetMaxPoolPriceDeviationRate(cross(cur), 0)
	foo.Transfer(cross(cur), lpAddr, 50_000_000)
	bar.Transfer(cross(cur), lpAddr, 50_000_000)

	testing.SetRealm(lpRealm)
	foo.Approve(cross(cur), poolAddr, maxApprove)
	bar.Approve(cross(cur), poolAddr, maxApprove)
	position.Mint(
		cross(cur),
		barPath,
		fooPath,
		fee,
		-12000,
		12000,
		liquidity,
		liquidity,
		"0",
		"0",
		time.Now().Unix()+3600,
		lpAddr,
		"",
	)

	poolPath := pool.GetPoolPath(barPath, fooPath, fee)
	info(ufmt.Sprintf("CreatePool BAR/FOO fee %d at tick 0 by admin; lp mints a position of %s BAR and %s FOO in ticks [-12000, 12000]", fee, liquidity, liquidity))

	return poolPath
}

// skipToSlot skips blocks (5s each) until the group's next round is due:
// a new group waits for the first slot of its interval.
func skipToSlot(groupID string) {
	group, err := dca.GetGroup(groupID)
	if err != nil {
		panic(err.Error())
	}

	wait := group.NextExecutionTimestamp() - time.Now().Unix()
	if wait > 0 {
		testing.SkipHeights((wait + 4) / 5)
	}
}

// Assertion helpers panic so a failure aborts the filetest; uassert with a
// bare testing.T only records errors and would let the scenario pass.
func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

func ok(cond bool, msg string) {
	if !cond {
		panic("assertion failed: " + msg)
	}
}

// Output:
// [INFO] GrantRole DCAKeeperRole to keeper by admin
// [INFO] CreatePool BAR/FOO fee 500 at tick 0 by admin; lp mints a position of 100000 BAR and 100000 FOO in ticks [-12000, 12000]
// [INFO] CreatePool BAR/FOO fee 3000 at tick 0 by admin; lp mints a position of 10000000 BAR and 10000000 FOO in ticks [-12000, 12000]
// [INFO] SetExecutionFeeRate 0 bps by admin
// [INFO] CreateOrder by alice
//     input   : FOO -> BAR, interval 60s, slot offset 0, 10000 FOO per round, 5 rounds
//     order   : #1 in FOO>BAR:60:0, deposit 50000 FOO
//
// [SCENARIO] 1. The quote ranks pools by output, not by fee tier
// [INFO] GetExecutionQuote FOO>BAR:60:0
//     round   : amountIn 10000 FOO, executable
//     pools   : BAR/FOO fee 500 quotes 9563 BAR, BAR/FOO fee 3000 quotes 9965 BAR
//     selected: BAR/FOO fee 3000: swap out 9965 BAR, execution fee 0 BAR, orders receive 9965 BAR
//
// [SCENARIO] 2. ExecuteGroup uses the quoted pool and receives the quoted output
// [INFO] ExecuteGroup FOO>BAR:60:0 by keeper
//     input   : expectedAmountIn 10000, amountOutMin 9965
//     result  : sold 10000 FOO, orders receive 9965 BAR, as quoted for BAR/FOO fee 3000
//
// [SCENARIO] done
