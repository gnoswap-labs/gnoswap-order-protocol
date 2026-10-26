package impl

import (
	"strings"
	"time"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/utils/v1"
	"gno.land/p/onbloc/json/v0"

	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/router"
)

// GetConfigJSON returns the configuration and allowed intervals as JSON.
func (d *dcaOrderImpl) GetConfigJSON() string {
	config := d.store.GetConfig()

	allowedIntervals := config.AllowedIntervals()
	intervals := make([]*json.Node, 0, len(allowedIntervals))
	for _, interval := range allowedIntervals {
		intervals = append(intervals, intNode(interval))
	}

	return marshal(map[string]*json.Node{
		"creationFeeBps":        intNode(config.CreationFeeBps()),
		"executionFeeBps":       intNode(config.ExecutionFeeBps()),
		"minAmountPerExecution": intNode(config.MinAmountPerExecution()),
		"maxTotalExecutions":    intNode(config.MaxTotalExecutions()),
		"twapWindow":            intNode(config.TwapWindow()),
		"maxTickDeviation":      intNode(config.MaxTickDeviation()),
		"minExecutionGapBps":    intNode(config.MinExecutionGapBps()),
		"maxSettleBatch":        intNode(config.MaxSettleBatch()),
		"allowedIntervals":      json.ArrayNode("", intervals),
	})
}

// GetOrderJSON returns an active order as JSON, or "" if it does not exist.
// 64-bit integers are strings, so float64 JSON parsers keep them exact.
func (d *dcaOrderImpl) GetOrderJSON(orderID uint64) string {
	order, err := d.getOrder(orderID)
	if err != nil {
		return ""
	}

	group, err := d.getGroup(order.GroupID())
	if err != nil {
		panic(err.Error())
	}

	claimable, err := owedOutput(order, group)
	if err != nil {
		panic(err.Error())
	}

	return marshal(map[string]*json.Node{
		"id":                 uintNode(order.ID()),
		"owner":              json.StringNode("", order.Owner().String()),
		"groupId":            json.StringNode("", order.GroupID()),
		"tokenIn":            json.StringNode("", group.TokenIn()),
		"tokenOut":           json.StringNode("", group.TokenOut()),
		"interval":           intNode(group.Interval()),
		"amountPerExecution": intNode(order.AmountPerExecution()),
		"totalExecutions":    intNode(order.TotalExecutions()),
		"executedRounds":     uintNode(executedRounds(order, group)),
		"startRound":         uintNode(order.StartRound()),
		"endRound":           uintNode(order.EndRound()),
		"cancelRound":        uintNode(order.CancelRound()),
		"accDebtX128":        json.StringNode("", order.AccDebtX128().ToString()),
		"claimedOut":         json.StringNode("", order.ClaimedOut().ToString()),
		"claimable":          json.StringNode("", claimable.ToString()),
		"refundedIn":         intNode(order.RefundedIn()),
		"feePaid":            intNode(order.FeePaid()),
		"status":             json.StringNode("", order.Status().String()),
		"createdAt":          intNode(order.CreatedAt()),
		"createdAtHeight":    intNode(order.CreatedAtHeight()),
		"finalizedAt":        intNode(order.FinalizedAt()),
	})
}

// GetClaimable returns what the next Claim of an active order pays.
func (d *dcaOrderImpl) GetClaimable(orderID uint64) int64 {
	order, err := d.getOrder(orderID)
	if err != nil {
		return 0
	}

	group, err := d.getGroup(order.GroupID())
	if err != nil {
		panic(err.Error())
	}

	payout, err := claimable(order, group)
	if err != nil {
		panic(err.Error())
	}

	return payout
}

// GetOrderIDsByOwner pages an owner's active order IDs.
func (d *dcaOrderImpl) GetOrderIDsByOwner(owner address, startAfterID uint64, count int) string {
	if count <= 0 {
		return ""
	}

	prefix := pdca.OwnerOrderPrefix(owner)
	start := prefix
	if startAfterID > 0 {
		if startAfterID == ^uint64(0) {
			return ""
		}
		start = pdca.OwnerOrderKey(owner, startAfterID+1)
	}

	ids := []string{}
	d.store.GetOrdersByOwner().Iterate(start, pdca.PrefixEnd(prefix), func(_ string, value any) bool {
		ids = append(ids, utils.FormatUint(value.(uint64)))

		return len(ids) >= count
	})

	return strings.Join(ids, ",")
}

// GetOrderIDsByGroup pages a group's active order IDs.
func (d *dcaOrderImpl) GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) string {
	if count <= 0 {
		return ""
	}

	orderIDs, _ := d.groupOrderIDs(groupID, startAfterID, count)

	ids := make([]string, 0, len(orderIDs))
	for _, id := range orderIDs {
		ids = append(ids, utils.FormatUint(id))
	}

	return strings.Join(ids, ",")
}

// GetGroupJSON returns a group as JSON, or "" if it does not exist.
func (d *dcaOrderImpl) GetGroupJSON(groupID string) string {
	group, err := d.getGroup(groupID)
	if err != nil {
		return ""
	}

	return marshal(map[string]*json.Node{
		"id":              json.StringNode("", group.ID()),
		"tokenIn":         json.StringNode("", group.TokenIn()),
		"tokenOut":        json.StringNode("", group.TokenOut()),
		"interval":        intNode(group.Interval()),
		"round":           uintNode(group.Round()),
		"rate":            intNode(group.Rate()),
		"accX128":         json.StringNode("", group.AccX128().ToString()),
		"nextExecutionAt": intNode(group.NextExecutionAt()),
		"lastExecutedAt":  intNode(group.LastExecutedAt()),
		"lastPoolPath":    json.StringNode("", group.LastPoolPath()),
		"activeOrders":    intNode(group.ActiveOrders()),
		"totalAmountIn":   json.StringNode("", group.TotalAmountIn().ToString()),
		"totalAmountOut":  json.StringNode("", group.TotalAmountOut().ToString()),
		"executable":      json.BoolNode("", d.isExecutable(group, time.Now().Unix())),
	})
}

// GetGroupIDs pages group IDs in key order.
func (d *dcaOrderImpl) GetGroupIDs(offset int, count int) string {
	if offset < 0 || count <= 0 {
		return ""
	}

	ids := []string{}
	d.store.GetGroups().IterateByOffset(offset, count, func(key string, _ any) bool {
		ids = append(ids, key)
		return false
	})

	return strings.Join(ids, ",")
}

// GetExecutableGroups lists due groups after the cursor entry.
// The schedule index is ordered by next execution time,
// so the scan stops at the first group that is not yet due.
// The price guard is not evaluated; a listed round may still revert.
func (d *dcaOrderImpl) GetExecutableGroups(cursor string, count int) string {
	if count <= 0 {
		return ""
	}

	start, err := pdca.ParseScheduleCursor(cursor)
	if err != nil {
		panic(makeErrorWithDetails(errInvalidCursor, cursor).Error())
	}

	// Rounds cannot run while execution or withdrawals are halted.
	if d.executionHalted() {
		return ""
	}

	now := time.Now().Unix()
	entries := []string{}
	d.store.GetScheduledGroups().Iterate(start, "", func(key string, value any) bool {
		if key == start && start != "" {
			return false
		}

		next := pdca.ScheduleKeyTime(key)
		if next > now {
			return true
		}

		entries = append(entries, pdca.FormatScheduleCursor(next, value.(string)))

		return len(entries) >= count
	})

	return strings.Join(entries, ",")
}

// GetExecutionQuote reports how the group's next round would trade now.
// Every eligible pool is quoted here, even a single one,
// so the selection and output match ExecuteGroup in the same block.
func (d *dcaOrderImpl) GetExecutionQuote(groupID string) string {
	group, err := d.getGroup(groupID)
	if err != nil {
		return ""
	}

	config := d.store.GetConfig()
	amountIn := group.Rate()
	executionFee, err := pdca.ExecutionFee(amountIn, config.ExecutionFeeBps())
	if err != nil {
		panic(err.Error())
	}
	selectedPool := ""
	expectedOut := int64(0)
	candidateNodes := []*json.Node{}

	if amountIn > 0 {
		swapFee := router.GetSwapFee()
		selected, candidates := selectPool(config, group.TokenIn(), group.TokenOut(), amountIn-executionFee, true)
		if selected != nil {
			selectedPool = selected.poolPath
			expectedOut = afterRouterFee(selected.quoteOut, swapFee)
		}

		for _, c := range candidates {
			out := int64(0)
			if c.quoted {
				out = afterRouterFee(c.quoteOut, swapFee)
			}

			candidateNodes = append(candidateNodes, json.ObjectNode("", map[string]*json.Node{
				"poolPath":  json.StringNode("", c.poolPath),
				"eligible":  json.BoolNode("", c.eligible()),
				"reason":    json.StringNode("", c.reason),
				"amountOut": intNode(out),
			}))
		}
	}

	return marshal(map[string]*json.Node{
		"groupId":           json.StringNode("", group.ID()),
		"tokenIn":           json.StringNode("", group.TokenIn()),
		"tokenOut":          json.StringNode("", group.TokenOut()),
		"amountIn":          intNode(amountIn),
		"executionFee":      intNode(executionFee),
		"executable":        json.BoolNode("", d.isExecutable(group, time.Now().Unix())),
		"selectedPool":      json.StringNode("", selectedPool),
		"expectedAmountOut": intNode(expectedOut),
		"candidates":        json.ArrayNode("", candidateNodes),
	})
}

// GetPendingFee returns the unwithdrawn creation fees of a token.
func (d *dcaOrderImpl) GetPendingFee(tokenPath string) int64 {
	return d.pendingFee(tokenPath)
}

// owedOutput returns all output an order has accrued and not been paid.
func owedOutput(order *pdca.Order, group *pdca.Group) (*u256.Uint, error) {
	endAcc, _, err := settlementAcc(order, group)
	if err != nil {
		return nil, err
	}

	owed, err := pdca.OwedOutput(order.AmountPerExecution(), endAcc, order.AccDebtX128())
	if err != nil {
		return nil, makeErrorWithDetails(errInvalidState, err.Error())
	}

	return owed, nil
}

// claimable returns what the next Claim pays, at most one int64 transfer.
func claimable(order *pdca.Order, group *pdca.Group) (int64, error) {
	endAcc, _, err := settlementAcc(order, group)
	if err != nil {
		return 0, err
	}

	payout, _, _, err := settle(order.AmountPerExecution(), endAcc, order.AccDebtX128())
	return payout, err
}

// isExecutable reports whether the schedule and halts allow
// the group's next round now. The price guard is not evaluated here.
func (d *dcaOrderImpl) isExecutable(group *pdca.Group, now int64) bool {
	return group.Rate() > 0 && now >= group.NextExecutionAt() && !d.executionHalted()
}

func (d *dcaOrderImpl) executionHalted() bool {
	return halt.IsHalted(halt.TargetDCA, halt.OperationExecute) || halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw)
}

// afterRouterFee deducts the router fee, floor(amount * swapFee / 10000),
// as the router does on swap output.
func afterRouterFee(amount int64, swapFee uint64) int64 {
	fee := u256.MulDiv(u256.NewUint(uint64(amount)), u256.NewUint(swapFee), u256.NewUint(10_000))
	return amount - int64(fee.Uint64())
}

func marshal(fields map[string]*json.Node) string {
	b, err := json.Marshal(json.ObjectNode("", fields))
	if err != nil {
		panic(err.Error())
	}

	return string(b)
}

func intNode(v int64) *json.Node {
	return json.StringNode("", utils.FormatInt(v))
}

func uintNode(v uint64) *json.Node {
	return json.StringNode("", utils.FormatUint(v))
}
