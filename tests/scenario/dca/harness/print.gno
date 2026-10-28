package harness

import (
	"strconv"
	"strings"

	dca "gno.land/r/gnoswap/order/dca"
)

// Every action prints its exact results in one labeled line, so a
// filetest's `// Output:` golden pins them on top of the assertions:
//
//	[CREATE] order=1 owner=alice group=FOO>BAR:60:0 amountPerExecution=1000 rounds=1-3 deposit=3000
//	[LOG] order=1 logs=[1-3]
//	[ROUND] group=FOO>BAR:60:0 round=1 amountIn=1000 swapOut=997 routerFee=1 executionFee=1 protocolFee=1 orderOut=995 next=1234568040
//	[CLAIM] order=1 owner=alice paid=995 claimedAmount=995 debtX128=... status=active
//	[CANCEL] order=1 refund=2000 paid=0
//	[PAGE] group=FOO>BAR:60:0 after=0 max=10 claimed=2 next=0
//	[ESCROW] FOO=2000 BAR=995 pendingProtocolFee=FOO:0,BAR:0
//	[CONFIG] executionFeeRate=30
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

// Print prints "[TAG] k1=v1 k2=v2 ...".
func Print(tag string, kv ...any) {
	s := "[" + tag + "]"

	for i := 0; i+1 < len(kv); i += 2 {
		s += " " + kv[i].(string) + "=" + format(kv[i+1])
	}

	println(s)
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

// PrintEscrow prints the DCA realm's balances and pending protocol fees.
func PrintEscrow() {
	Print("ESCROW", "FOO", Escrow(FooPath), "BAR", Escrow(BarPath), "pendingProtocolFee",
		"FOO:"+strconv.FormatInt(dca.GetPendingProtocolFeeAmount(FooPath), 10)+
			",BAR:"+strconv.FormatInt(dca.GetPendingProtocolFeeAmount(BarPath), 10))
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

	Print("LOG", "order", orderID, "logs", "["+strings.Join(ranges, " ")+"]")
}

func printClaim(tag string, o *Order, amount int64) {
	status := "completed"
	debt := o.debt.ToString()

	if o.Active {
		status = "active"
	}

	Print(tag, "order", o.ID, "owner", o.Owner, "paid", amount, "claimedAmount", o.Paid, "debtX128", debt, "status", status)
}
