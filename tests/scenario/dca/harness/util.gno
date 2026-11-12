package harness

import (
	"strconv"
	"strings"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
)

// Eq panics unless want == got.
func Eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}

// Ok panics unless cond holds.
func Ok(cond bool, msg string) {
	if !cond {
		panic("assertion failed: " + msg)
	}
}

// Aborts panics unless fn aborts with a message containing substr.
// fn makes its cross-call with the filetest's own cur.
func Aborts(substr string, fn func()) {
	// An empty substring would match any failure, including an unexpected panic.
	if substr == "" {
		panic("harness: Aborts needs a non-empty expected error")
	}

	r := revive(fn)
	if r == nil {
		panic("assertion failed: expected abort containing " + substr)
	}

	msg := ufmt.Sprintf("%v", r)
	if !strings.Contains(msg, substr) {
		panic("assertion failed: expected abort containing " + substr + ", got " + msg)
	}

	Expect("reverted with \"" + substr + "\"")
}

// Field extracts a string field from a flat JSON object.
func Field(jsonText string, key string) string {
	marker := `"` + key + `":"`

	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}

	start += len(marker)

	return jsonText[start : start+strings.Index(jsonText[start:], `"`)]
}

// QuotedMaxRate returns the maxExecutionFeeRate GetExecutionQuote reports
// for a group: the highest fee rate of the orders its next round sells.
func QuotedMaxRate(groupID string) int64 {
	return ParseInt(Field(dca.GetExecutionQuote(groupID), "maxExecutionFeeRate"))
}

func ParseInt(value string) int64 {
	parsed, err := strconv.ParseInt(value, 10, 64)
	if err != nil {
		panic(err.Error())
	}

	return parsed
}

func MustGroup(group *pdca.Group, err error) *pdca.Group {
	if err != nil {
		panic(err.Error())
	}

	return group
}

func MustOrder(order *pdca.Order, err error) *pdca.Order {
	if err != nil {
		panic(err.Error())
	}

	return order
}

// OrderExists reports whether an order is still stored.
func OrderExists(orderID uint64) bool {
	return dca.ExistsOrder(orderID)
}

// ExecutionLogs returns an order's unreleased execution logs.
func ExecutionLogs(orderID uint64) []*pdca.ExecutionLog {
	logs, err := dca.GetOrderExecutionLogs(orderID, 1_000_000)
	if err != nil {
		panic(err.Error())
	}

	return logs
}

// DueIDs joins the IDs of the groups returned by GetExecutableGroups.
func DueIDs(groups []*pdca.Group, err error) string {
	if err != nil {
		panic(err.Error())
	}

	ids := []string{}
	for _, group := range groups {
		ids = append(ids, group.ID())
	}

	return strings.Join(ids, ",")
}

// GroupIDs returns the first count group IDs.
func GroupIDs(count int) string {
	groupIDs := []string{}
	dca.GetGroups().IterateByOffset(0, count, func(key string, _ any) bool {
		groupIDs = append(groupIDs, key)
		return false
	})

	return strings.Join(groupIDs, ",")
}

func JoinInt64s(values []int64) string {
	out := []string{}
	for _, v := range values {
		out = append(out, strconv.FormatInt(v, 10))
	}

	return "[" + strings.Join(out, " ") + "]"
}

func JoinUint64s(values []uint64) string {
	out := []string{}
	for _, v := range values {
		out = append(out, strconv.FormatUint(v, 10))
	}

	return "[" + strings.Join(out, " ") + "]"
}
