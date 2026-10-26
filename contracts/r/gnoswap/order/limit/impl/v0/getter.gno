package impl

import (
	"strconv"
	"strings"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	"gno.land/p/gnoswap/utils/v1"
	"gno.land/p/onbloc/json/v0"
	"gno.land/r/gnoswap/router"
)

func (l *limitOrderImpl) queryOrder(orderID uint64) *plimit.Order {
	value := l.store.GetOrders().Get(plimit.OrderKey(orderID))
	if value == nil {
		return nil
	}
	order, ok := value.(*plimit.Order)
	if !ok || order == nil {
		panic(makeErrorWithDetails(errInvalidState, "invalid stored order").Error())
	}
	return order
}

// GetOrderJSON retains completed/cancelled/expired history. Numbers are strings
// so clients do not lose int64/uint64 precision through float64 JSON parsers.
func (l *limitOrderImpl) GetOrderJSON(orderID uint64) string {
	order := l.queryOrder(orderID)
	if order == nil {
		return ""
	}
	now := time.Now().Unix()
	return marshal(map[string]*json.Node{
		"id": uintNode(order.ID()), "owner": json.StringNode("", order.Owner().String()),
		"poolPath": json.StringNode("", order.PoolPath()),
		"tokenIn":  json.StringNode("", order.TokenIn()), "tokenOut": json.StringNode("", order.TokenOut()),
		"amountIn": intNode(order.AmountIn()), "minAmountOut": intNode(order.MinAmountOut()),
		"slippageBps": intNode(order.SlippageBps()), "feeBps": intNode(order.FeeBps()),
		"feeRecipient": json.StringNode("", order.FeeRecipient().String()),
		"status":       json.StringNode("", order.Status().String()),
		"createdAt":    intNode(order.CreatedAt()), "expiredAt": intNode(order.ExpiredAt()),
		"filledInput": intNode(order.FilledInput()), "refundedInput": intNode(order.RefundedInput()),
		"grossOutput": intNode(order.GrossOutput()), "executionFee": intNode(order.ExecutionFee()),
		"remainingInput": intNode(order.RemainingInput()),
		"userOutput":     intNode(order.GrossOutput() - order.ExecutionFee()),
		"active":         json.BoolNode("", order.IsActive(now)), "expired": json.BoolNode("", order.IsExpired(now)),
	})
}

func (l *limitOrderImpl) GetConfigJSON() string {
	config := l.store.GetConfig()
	return marshal(map[string]*json.Node{
		"executionFeeBps":  intNode(config.ExecutionFeeBps()),
		"minOrderDuration": intNode(config.MinOrderDuration()),
		"maxOrderDuration": intNode(config.MaxOrderDuration()),
		"maxCleanupBatch":  intNode(config.MaxCleanupBatch()),
	})
}

func queryLimit(count int) int {
	if count < 0 {
		return 0
	}
	if count > plimit.MaxQueryCount {
		return plimit.MaxQueryCount
	}
	return count
}

func (l *limitOrderImpl) GetOrderIDs(startAfterID uint64, count int) string {
	count = queryLimit(count)
	if count == 0 {
		return ""
	}
	ids := make([]string, 0, count)
	l.store.GetOrders().Iterate(plimit.OrderKey(startAfterID), "", func(_ string, value any) bool {
		order := value.(*plimit.Order)
		if order.ID() <= startAfterID {
			return false
		}
		ids = append(ids, utils.FormatUint(order.ID()))
		return len(ids) == count
	})
	return strings.Join(ids, ",")
}

func (l *limitOrderImpl) GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string {
	count = queryLimit(count)
	if count == 0 {
		return ""
	}
	ids := make([]string, 0, count)
	prefix := plimit.OwnerOrderPrefix(owner)
	l.store.GetOrdersByOwner().Iterate(plimit.OwnerOrderKey(owner, startAfterID), plimit.PrefixEnd(prefix), func(_ string, value any) bool {
		id := value.(uint64)
		if id <= startAfterID {
			return false
		}
		ids = append(ids, utils.FormatUint(id))
		return len(ids) == count
	})
	return strings.Join(ids, ",")
}

// GetExecutionQuote reports current fixed-route economic eligibility, not a
// transaction guarantee. Execution revalidates state and actual balances.
func (l *limitOrderImpl) GetExecutionQuote(orderID uint64, amountIn int64) string {
	order := l.queryOrder(orderID)
	if order == nil {
		return ""
	}
	if amountIn == 0 {
		amountIn = order.RemainingInput()
	}
	output, fee, minimum, err := quoteOrder(order, amountIn, time.Now().Unix())
	reason := ""
	if err != nil {
		reason = err.Error()
	}
	return marshal(map[string]*json.Node{
		"orderId": uintNode(order.ID()), "poolPath": json.StringNode("", order.PoolPath()),
		"amountIn": intNode(amountIn), "routerNetOutput": intNode(output),
		"executionFee": intNode(fee), "userOutput": intNode(output - fee),
		"minimumUserOutput": intNode(minimum), "executable": json.BoolNode("", err == nil),
		"error": json.StringNode("", reason),
	})
}

func quoteOrder(order *plimit.Order, amountIn, now int64) (int64, int64, int64, error) {
	if err := validateExecution(order, amountIn, now); err != nil {
		return 0, 0, 0, err
	}
	minimum, err := order.MinimumUserOutput(amountIn)
	if err != nil {
		return 0, 0, 0, err
	}
	inputString, outputString, err := router.DrySwapRoute(order.TokenIn(), order.TokenOut(), strconv.FormatInt(amountIn, 10), "EXACT_IN", buildOrderRoutePath(order), "100", "0")
	if err != nil {
		return 0, 0, minimum, err
	}
	input, err := parseRouterAmount(inputString)
	if err != nil || input != amountIn {
		return 0, 0, minimum, plimit.ErrInvalidFillAmount
	}
	// DrySwapRoute already deducts the Router fee; never subtract it twice.
	output, err := parseRouterAmount(outputString)
	if err != nil {
		return 0, 0, minimum, plimit.ErrInsufficientOutput
	}
	if output > plimit.MaxInt64-order.GrossOutput() {
		return output, 0, minimum, plimit.ErrAmountOverflow
	}
	cumulativeFee, err := plimit.CumulativeExecutionFee(order.GrossOutput()+output, order.FeeBps())
	if err != nil {
		return output, 0, minimum, err
	}
	fee := cumulativeFee - order.ExecutionFee()
	if output-fee < minimum {
		return output, fee, minimum, plimit.ErrSlippageExceeded
	}
	return output, fee, minimum, nil
}

func marshal(fields map[string]*json.Node) string {
	data, err := json.Marshal(json.ObjectNode("", fields))
	if err != nil {
		panic(err.Error())
	}
	return string(data)
}

func intNode(value int64) *json.Node {
	return json.StringNode("", utils.FormatInt(value))
}

func uintNode(value uint64) *json.Node {
	return json.StringNode("", utils.FormatUint(value))
}
