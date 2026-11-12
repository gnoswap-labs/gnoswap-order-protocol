package harness

import (
	"strconv"
	"strings"

	dca "gno.land/r/gnoswap/order/dca"
)

// Scenario output is meant to be read as a log of the scenario:
//
//	[SCENARIO] a step of the scenario, printed by the filetest,
//	           followed by a blank line once the step ends
//	[INFO]     an action and who ran it, printed by the harness,
//	           followed by indented details: its inputs and exact results
//	[EXPECT]   an expected rejection, printed once the call aborted as expected
//
// For example:
//
//	[INFO] CreateOrder by alice
//	    input   : FOO -> BAR, interval 60s, slot offset 0, 1000 FOO per round, 3 rounds
//	    order   : #1 in FOO>BAR:60:0, rounds 1-3, deposit 3000 FOO, next round at 1234567920
//	    logs    : rounds 1-3
//	    escrow  : 3000 FOO, 0 BAR, pending execution fee 0 FOO / 0 BAR
//	[EXPECT] reverted with "[GNOSWAP-ORDER-DCA-009]"
//
// A filetest's `// Output:` golden pins these values on top of the
// assertions. Values are deterministic: the filetest clock and test
// addresses are fixed, and nothing is printed in map iteration order.

var names = map[address]string{}

// Name returns the test account name of an address, or the address.
func Name(addr address) string {
	if name, ok := names[addr]; ok {
		return name
	}

	return addr.String()
}

// Label shortens a group ID: FOO>BAR:<interval>:<slotOffset>.
func Label(groupID string) string {
	parts := strings.Split(groupID, ":")
	if len(parts) != 4 {
		return groupID
	}

	return symbol(parts[0]) + ">" + symbol(parts[1]) + ":" + parts[2] + ":" + parts[3]
}

func symbol(tokenPath string) string {
	return tokenPath[strings.LastIndex(tokenPath, ".")+1:]
}

// Info prints an action line, "[INFO] <text>".
func Info(text string) {
	println("[INFO] " + text)
}

// Detail prints an indented "<key>: <value>" line under an action.
func Detail(key string, value string) {
	for len(key) < 8 {
		key += " "
	}

	println("    " + key + ": " + value)
}

// Expect prints "[EXPECT] <text>".
func Expect(text string) {
	println("[EXPECT] " + text)
}

// Amount formats an amount of a token: "<amount> <symbol>".
func Amount(amount int64, tokenPath string) string {
	return strconv.FormatInt(amount, 10) + " " + symbol(tokenPath)
}

func itoa(v int64) string  { return strconv.FormatInt(v, 10) }
func utoa(v uint64) string { return strconv.FormatUint(v, 10) }

func roundRange(first uint64, last uint64) string {
	if first == last {
		return utoa(first)
	}

	return utoa(first) + "-" + utoa(last)
}

// PrintEscrow prints the DCA realm's balances and pending execution fees.
func PrintEscrow() {
	Detail("escrow", Amount(Escrow(FooPath), FooPath)+", "+Amount(Escrow(BarPath), BarPath)+
		", pending execution fee "+Amount(dca.GetPendingExecutionFeeAmount(FooPath), FooPath)+
		" / "+Amount(dca.GetPendingExecutionFeeAmount(BarPath), BarPath))
}

// PrintLogs prints an order's unreleased execution logs as round ranges.
func PrintLogs(orderID uint64) {
	Detail("logs", logRanges(orderID))
}

func logRanges(orderID uint64) string {
	ranges := []string{}

	for _, l := range ExecutionLogs(orderID) {
		ranges = append(ranges, roundRange(l.FirstRound(), l.LastRound()))
	}

	if len(ranges) == 0 {
		return "none"
	}

	return "rounds " + strings.Join(ranges, ", ")
}

// payout describes an order's payout: the amount paid to its owner,
// the total claimed, and the order status.
func payout(o *Order, amount int64) string {
	token := ModelGroup(o.GroupID).OutputToken
	status := "completed"

	if o.Active {
		status = "active"
	}

	return Amount(amount, token) + " to " + Name(o.Owner) + ", " + Amount(o.Paid, token) + " claimed in total, " +
		"execution fee " + Amount(o.Fee, token) + " at " + itoa(o.Rate) + " bps, " + status
}
