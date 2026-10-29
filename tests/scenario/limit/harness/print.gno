package harness

import (
	"strings"
	"time"

	ufmt "gno.land/p/nt/ufmt/v0"

	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

// Info prints measured action results in the same key=value format as DCA scenarios.
func Info(action string, kv ...any) {
	println("[INFO] " + action + formatPairs(kv))
}

// Expect prints a rejection only after the expected abort has been observed.
func Expect(outcome string, kv ...any) {
	println("[EXPECT] " + outcome + formatPairs(kv))
}

func formatPairs(kv []any) string {
	if len(kv)%2 != 0 {
		panic("harness: output requires key/value pairs")
	}

	text := ""
	for i := 0; i < len(kv); i += 2 {
		text += " " + kv[i].(string) + "=" + formatValue(kv[i+1])
	}

	return text
}

func formatValue(value any) string {
	if ids, ok := value.([]uint64); ok {
		items := []string{}
		for _, id := range ids {
			items = append(items, ufmt.Sprintf("%d", id))
		}

		return "[" + strings.Join(items, " ") + "]"
	}

	return ufmt.Sprintf("%v", value)
}

func symbol(tokenPath string) string {
	return tokenPath[strings.LastIndex(tokenPath, ".")+1:]
}

// PrintOrder reads the live order; removed orders are not labelled as filled or cancelled.
func PrintOrder(orderID uint64) {
	o := lo.GetOrder(orderID)
	if o == nil {
		Info("order", "id", orderID, "status", "removed", "globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
		return
	}

	Info("order", "id", o.ID(), "owner", o.Owner().String(), "pair", symbol(o.TokenIn())+">"+symbol(o.TokenOut()),
		"status", o.Status(time.Now().Unix()).String(), "making", o.MakingAmount(), "taking", o.TakingAmount(),
		"slippageBps", o.SlippageBps(), "executionFeeRate", o.ExecutionFeeRate(), "expiresAt", o.ExpiresAt(),
		"filled", o.FilledInput(), "refunded", o.RefundedInput(), "remaining", o.RemainingInput(),
		"gross", o.GrossOutput(), "executionFee", o.ExecutionFee(), "ownerNet", o.GrossOutput()-o.ExecutionFee(),
		"globalIndex", lo.GetOrders().Size(), "ownerIndex", lo.GetOrdersByOwner().Size())
}

// PrintEscrow reports custody, including donations and fees awaiting collection.
func PrintEscrow() {
	Info("escrow", "FOO", foo.BalanceOf(lo.Address()), "BAR", bar.BalanceOf(lo.Address()),
		"pendingFeeFOO", lo.GetPendingExecutionFeeAmount(fooPath), "pendingFeeBAR", lo.GetPendingExecutionFeeAmount(barPath))
}

func PrintConfig() {
	c := lo.GetConfig()
	Info("config", "executionFeeRate", c.ExecutionFeeRate(), "minMakingAmount", c.MinMakingAmount(),
		"dustThreshold", c.DustThreshold(), "minOrderDuration", c.MinOrderDuration(),
		"maxOrderDuration", c.MaxOrderDuration(), "maxCleanupBatchSize", c.MaxCleanupBatchSize())
}
