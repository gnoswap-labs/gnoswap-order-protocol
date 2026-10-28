package impl

import (
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/utils/v1"
	"gno.land/p/onbloc/json/v0"

	"gno.land/r/gnoswap/router"
)

// Getters return copies of stored orders, groups, and configs.
// A stored pointer must never leave the realm: methods of pdca types run
// with the storing realm's authority, so a caller holding the pointer
// could mutate state through its setters.

// GetConfig returns a copy of the configuration.
func (d *dcaOrderImpl) GetConfig() *pdca.Config {
	return d.store.GetConfig().Clone()
}

// GetOrder returns a copy of an active order.
func (d *dcaOrderImpl) GetOrder(orderID uint64) (*pdca.Order, error) {
	order, err := d.getOrder(orderID)
	if err != nil {
		return nil, err
	}

	return order.Clone(), nil
}

// GetClaimableAmount returns what the next Claim of an active order pays.
func (d *dcaOrderImpl) GetClaimableAmount(orderID uint64) int64 {
	order, group, err := d.getOrderWithGroup(orderID)
	if err != nil {
		return 0
	}

	claimableAmount, err := calculateClaimableAmount(order, group)
	if err != nil {
		panic(err.Error())
	}

	return claimableAmount
}

// GetOrderIDsByOwner pages an owner's active order IDs.
func (d *dcaOrderImpl) GetOrderIDsByOwner(owner address, startAfterID uint64, count int) []uint64 {
	if count <= 0 {
		return []uint64{}
	}

	prefix := pdca.OwnerOrderPrefix(owner)
	start := prefix

	if startAfterID > 0 {
		if startAfterID == ^uint64(0) {
			return []uint64{}
		}

		start = pdca.OwnerOrderKey(owner, gnsmath.SafeAddUint64(startAfterID, 1))
	}

	orderIDs := []uint64{}

	d.store.GetOrdersByOwner().Iterate(start, pdca.PrefixEnd(prefix), func(_ string, value any) bool {
		orderIDs = append(orderIDs, value.(uint64))

		return len(orderIDs) >= count
	})

	return orderIDs
}

// GetOrderIDsByGroup pages a group's active order IDs.
func (d *dcaOrderImpl) GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) []uint64 {
	if count <= 0 {
		return []uint64{}
	}

	orderIDs, _ := d.getGroupOrderIDs(groupID, startAfterID, count)

	return orderIDs
}

// GetGroup returns a copy of a group.
func (d *dcaOrderImpl) GetGroup(groupID string) (*pdca.Group, error) {
	group, err := d.getGroup(groupID)
	if err != nil {
		return nil, err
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
func (d *dcaOrderImpl) GetGroupIDs(offset int, count int) []string {
	if offset < 0 || count <= 0 {
		return []string{}
	}

	groupIDs := []string{}
	d.store.GetGroups().IterateByOffset(offset, count, func(key string, _ any) bool {
		groupIDs = append(groupIDs, key)
		return false
	})

	return groupIDs
}

// GetExecutableGroups lists copies of due groups after the cursor entry.
// The schedule index is ordered by next execution timestamp,
// so the scan stops at the first group that is not yet due.
// Pools are not quoted; a listed round may still revert.
func (d *dcaOrderImpl) GetExecutableGroups(cursor string, count int) ([]*pdca.Group, error) {
	if count <= 0 {
		return []*pdca.Group{}, nil
	}

	start, err := pdca.ParseScheduleCursor(cursor)
	if err != nil {
		return nil, makeErrorWithDetails(errInvalidCursor, cursor)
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

		if pdca.ScheduleKeyTimestamp(key) > currentTimestamp {
			return true
		}

		groupIDs = append(groupIDs, value.(string))

		return len(groupIDs) >= count
	})

	groups := make([]*pdca.Group, 0, len(groupIDs))
	for _, groupID := range groupIDs {
		group, err := d.GetGroup(groupID)
		if err != nil {
			return nil, err
		}

		groups = append(groups, group)
	}

	return groups, nil
}

// GetExecutionLogs returns copies of up to count of an order's unreleased
// execution logs, oldest first.
func (d *dcaOrderImpl) GetExecutionLogs(orderID uint64, count int) ([]*pdca.ExecutionLog, error) {
	order, err := d.getOrder(orderID)
	if err != nil {
		return nil, err
	}

	return pdca.ExecutionLogs(d.store.GetExecutionLogs(), order, count), nil
}

// GetPendingExecutionFeeAmount returns the execution fee of tokenPath
// held by this realm until the protocol fee realm accepts it.
func (d *dcaOrderImpl) GetPendingExecutionFeeAmount(tokenPath string) int64 {
	return getPendingExecutionFeeAmount(d.store.GetPendingExecutionFees(), tokenPath)
}

// GetExecutionQuote reports how the group's next round would trade now.
// Every pool is quoted here, even a single one,
// so the selection and output match ExecuteGroup in the same block.
func (d *dcaOrderImpl) GetExecutionQuote(groupID string) string {
	group, err := d.getGroup(groupID)
	if err != nil {
		return ""
	}

	config := d.store.GetConfig()
	amountIn := group.OrderAmount()
	executionFeeRate := config.ExecutionFeeRate()
	selectedPoolPath := ""
	expectedAmountOut := int64(0)
	expectedExecutionFeeAmount := int64(0)
	candidateNodes := []*json.Node{}

	if amountIn > 0 {
		routerFeeRate := router.GetSwapFee()

		selectedPool, candidates := selectPool(group.InputToken(), group.OutputToken(), amountIn, true)
		if selectedPool != nil {
			expectedAmountOut = deductRouterFee(selectedPool.quotedAmountOut, routerFeeRate)
			selectedPoolPath = selectedPool.poolPath

			expectedExecutionFeeAmount, err = pdca.CalculateExecutionFeeAmount(expectedAmountOut, executionFeeRate)
			if err != nil {
				panic(err.Error())
			}
		}

		for _, candidate := range candidates {
			candidateAmountOut := int64(0)
			if candidate.isQuoted {
				candidateAmountOut = deductRouterFee(candidate.quotedAmountOut, routerFeeRate)
			}

			candidateNodes = append(candidateNodes, json.ObjectNode("", map[string]*json.Node{
				"poolPath":         json.StringNode("", candidate.poolPath),
				"eligible":         json.BoolNode("", candidate.isEligible()),
				"ineligibleReason": json.StringNode("", candidate.ineligibleReason),
				"amountOut":        intNode(candidateAmountOut),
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

// calculateClaimableAmount returns what the next Claim pays.
func calculateClaimableAmount(order *pdca.Order, group *pdca.Group) (int64, error) {
	endAccumulatedX128, _, err := getOrderEndAccumulatedOutputPerAmountX128(order, group)
	if err != nil {
		return 0, err
	}

	payoutAmount, err := calculatePayout(order.AmountPerExecution(), endAccumulatedX128, order.DebtX128())

	return payoutAmount, err
}

// isExecutable reports whether the schedule and halts allow
// the group's next round now. The price guard is not evaluated here.
func (d *dcaOrderImpl) isExecutable(group *pdca.Group, now int64) bool {
	return group.Rate() > 0 && now >= group.NextExecutionAt() && !d.executionHalted()
}

// isExecutionHalted reports whether rounds are halted,
// the check ExecuteGroup makes before running one.
func isExecutionHalted() bool {
	_, halted := haltedOperation(executionHaltOperations...)
	return halted
}

// deductRouterFee deducts the router fee, floor(amount * routerFeeRate / 10000),
// as the router does on swap output.
func deductRouterFee(amount int64, routerFeeRate uint64) int64 {
	routerFeeAmount := u256.MulDiv(u256.NewUint(uint64(amount)), u256.NewUint(routerFeeRate), u256.NewUint(10_000))
	return amount - int64(routerFeeAmount.Uint64())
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
