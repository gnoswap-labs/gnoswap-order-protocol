package harness

import (
	"strconv"
	"strings"

	dca "gno.land/r/gnoswap/order/dca"
)

// Scenario output uses three prefixes only:
//
//	[SCENARIO] a step of the scenario, printed by the filetest
//	[INFO]     the exact result of an action, printed by the harness
//	[EXPECT]   an expected rejection, printed once the call aborted as expected
//
// Every action prints its exact results in one [INFO] line, named after the
// action, so a filetest's `// Output:` golden pins them on top of the
// assertions:
//
//	[INFO] create order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-3 deposit=3000
//	[INFO] log order=1 logs=[1-3]
//	[INFO] round group=FOO>BAR:60:0 round=1 executor=keeper amountIn=1000 swapOut=997 routerFee=1 executionFee=1 orderOut=996 next=1234568040
//	[INFO] claim order=1 owner=alice paid=995 claimedAmount=995 debtX128=... status=active
//	[INFO] cancel order=1 refund=2000 paid=0
//	[INFO] page group=FOO>BAR:60:0 after=0 max=10 claimed=2 next=0
//	[INFO] escrow FOO=2000 BAR=996 pendingExecutionFee=FOO:0,BAR:0
//	[INFO] config executionFeeRate=30
//	[EXPECT] abort contains="[GNOSWAP-ORDER-DCA-010]"
//
// Values are deterministic: the filetest clock and test addresses are fixed,
// and nothing is printed in map iteration order.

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

// Info prints "[INFO] <action> k1=v1 k2=v2 ...".
func Info(action string, kv ...any) {
	println("[INFO] " + action + formatPairs(kv))
}

// Expect prints "[EXPECT] <outcome> k1=v1 k2=v2 ...".
func Expect(outcome string, kv ...any) {
	println("[EXPECT] " + outcome + formatPairs(kv))
}

func formatPairs(kv []any) string {
	s := ""
	for i := 0; i+1 < len(kv); i += 2 {
		s += " " + kv[i].(string) + "=" + format(kv[i+1])
	}

	return s
}

func format(v any) string {
	switch x := v.(type) {
	case string:
		return x
	case int:
		return strconv.Itoa(x)
	case int64:
		return strconv.FormatInt(x, 10)
	case uint64:
		return strconv.FormatUint(x, 10)
	case uint32:
		return strconv.FormatUint(uint64(x), 10)
	case bool:
		return strconv.FormatBool(x)
	case address:
		return Name(x)
	default:
		panic("harness: cannot print value")
	}
}

// PrintEscrow prints the DCA realm's balances and pending execution fees.
func PrintEscrow() {
	Info("escrow", "FOO", Escrow(FooPath), "BAR", Escrow(BarPath), "pendingExecutionFee",
		"FOO:"+strconv.FormatInt(dca.GetPendingExecutionFeeAmount(FooPath), 10)+
			",BAR:"+strconv.FormatInt(dca.GetPendingExecutionFeeAmount(BarPath), 10))
}

// PrintLogs prints an order's unreleased execution logs as round ranges.
func PrintLogs(orderID uint64) {
	ranges := []string{}

	for _, l := range ExecutionLogs(orderID) {
		r := strconv.FormatUint(l.FirstRound(), 10)
		if l.LastRound() != l.FirstRound() {
			r += "-" + strconv.FormatUint(l.LastRound(), 10)
		}

		ranges = append(ranges, r)
	}

	Info("log", "order", orderID, "logs", "["+strings.Join(ranges, " ")+"]")
}

func printClaim(action string, o *Order, amount int64) {
	status := "completed"
	debt := o.debt.ToString()

	if o.Active {
		status = "active"
	}

	Info(action, "order", o.ID, "owner", o.Owner, "paid", amount, "claimedAmount", o.Paid, "debtX128", debt, "status", status)
}
