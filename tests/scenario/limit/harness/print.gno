package harness

import (
	"strings"
	"time"

	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/common"
	lo "gno.land/r/gnoswap/order/limit"
)

var names = map[address]string{}

func RegisterName(addr address, name string) {
	names[addr] = name
}

func Name(addr address) string {
	if name, ok := names[addr]; ok {
		return name
	}

	return addr.String()
}

// Info and Detail follow the DCA harness: an action, then its exact results.
func Info(text string) {
	println("[INFO] " + text)
}

func Detail(key string, value any) {
	for len(key) < 8 {
		key += " "
	}

	println("    " + key + ": " + formatValue(value))
}

func Expect(text string) {
	println("[EXPECT] " + text)
}

func Amount(amount int64, tokenPath string) string {
	return ufmt.Sprintf("%d %s", amount, symbol(tokenPath))
}

func formatValue(value any) string {
	if ids, ok := value.([]uint64); ok {
		items := []string{}
		for _, id := range ids {
			items = append(items, ufmt.Sprintf("%d", id))
		}

		return "[" + strings.Join(items, ", ") + "]"
	}

	if addr, ok := value.(address); ok {
		return Name(addr)
	}

	switch value.(type) {
	case nil, string, bool, int, int8, int16, int32, int64, uint, uint8, uint16, uint32, uint64, float64, interface{ String() string }:
		return ufmt.Sprintf("%v", value)
	default:
		panic(ufmt.Sprintf("harness: unsupported detail value %T", value))
	}
}

func symbol(tokenPath string) string {
	return tokenPath[strings.LastIndex(tokenPath, ".")+1:]
}

// PrintOrder reports live state; removed orders are not labelled as filled or cancelled.
func PrintOrder(orderID uint64) {
	o := lo.GetOrder(orderID)
	if o == nil {
		Detail("order", ufmt.Sprintf("#%d removed", orderID))
		printIndexes()

		return
	}

	Detail("order", ufmt.Sprintf("#%d by %s, %s -> %s, %s", o.ID(), Name(o.Owner()), symbol(o.TokenIn()), symbol(o.TokenOut()), o.Status(time.Now().Unix()).String()))
	Detail("terms", ufmt.Sprintf("%s for %s, slippage %d bps, execution fee %d bps, expires at %d",
		Amount(o.MakingAmount(), o.TokenIn()), Amount(o.TakingAmount(), o.TokenOut()), o.SlippageBps(), o.ExecutionFeeRate(), o.ExpiresAt()))
	Detail("settled", ufmt.Sprintf("filled %s, refunded %s, remaining %s",
		Amount(o.FilledInput(), o.TokenIn()), Amount(o.RefundedInput(), o.TokenIn()), Amount(o.RemainingInput(), o.TokenIn())))
	Detail("output", ufmt.Sprintf("gross %s, execution fee %s, owner net %s",
		Amount(o.GrossOutput(), o.TokenOut()), Amount(o.ExecutionFee(), o.TokenOut()), Amount(o.GrossOutput()-o.ExecutionFee(), o.TokenOut())))
	printIndexes()
}

func printIndexes() {
	Detail("indexes", ufmt.Sprintf("%d global, %d owner entries", lo.GetOrders().Size(), lo.GetOrdersByOwner().Size()))
}

func PrintEscrow() {
	printCustody(fooPath, barPath)
}

func printCustody(tokenIn, tokenOut string) {
	Detail("escrow", Amount(common.BalanceOf(tokenIn, lo.Address()), tokenIn)+", "+Amount(common.BalanceOf(tokenOut, lo.Address()), tokenOut))
	Detail("pending", Amount(lo.GetPendingExecutionFeeAmount(tokenIn), tokenIn)+" / "+Amount(lo.GetPendingExecutionFeeAmount(tokenOut), tokenOut)+" execution fees")
}

func PrintConfig() {
	c := lo.GetConfig()

	Info("Limit configuration")
	Detail("fees", ufmt.Sprintf("execution fee %d bps", c.ExecutionFeeRate()))
	Detail("amounts", ufmt.Sprintf("minimum input %d raw units, dust threshold %d raw units", c.MinMakingAmount(), c.DustThreshold()))
	Detail("expiry", ufmt.Sprintf("duration %d-%ds", c.MinOrderDuration(), c.MaxOrderDuration()))
	Detail("cleanup", ufmt.Sprintf("at most %d orders examined per page", c.MaxCleanupBatchSize()))
}
