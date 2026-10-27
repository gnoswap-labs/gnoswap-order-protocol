package impl

import (
	"time"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/gnoswap/utils/v1"
	"gno.land/p/onbloc/json/v0"

	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/router"
)

// Getters return copies of stored orders, groups, and configs.
// A stored pointer must never leave the realm: methods of pdca types run
// with the storing realm's authority, so a caller holding the pointer
// could mutate state through its setters.

// GetConfig returns a copy of the configuration.
func (d *dcaOrderImpl) GetConfig() (*pdca.Config, error) {
	return d.store.GetConfig().Clone(), nil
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
func (d *dcaOrderImpl) GetOrderIDsByOwner(owner address, startAfterID uint64, count int) ([]uint64, error) {
	if count <= 0 {
		return []uint64{}, nil
	}

	prefix := pdca.OwnerOrderPrefix(owner)
	start := prefix
	if startAfterID > 0 {
		if startAfterID == ^uint64(0) {
			return []uint64{}, nil
		}
		start = pdca.OwnerOrderKey(owner, startAfterID+1)
	}

	orderIDs := []uint64{}
	d.store.GetOrdersByOwner().Iterate(start, pdca.PrefixEnd(prefix), func(_ string, value any) bool {
		orderIDs = append(orderIDs, value.(uint64))

		return len(orderIDs) >= count
	})

	return orderIDs, nil
}

// GetOrderIDsByGroup pages a group's active order IDs.
func (d *dcaOrderImpl) GetOrderIDsByGroup(groupID string, startAfterID uint64, count int) ([]uint64, error) {
	if count <= 0 {
		return []uint64{}, nil
	}

	orderIDs, _ := d.getGroupOrderIDs(groupID, startAfterID, count)

	return orderIDs, nil
}

// GetGroup returns a copy of a group.
func (d *dcaOrderImpl) GetGroup(groupID string) (*pdca.Group, error) {
	group, err := d.getGroup(groupID)
	if err != nil {
		return nil, err
	}

	return group.Clone(), nil
}

// GetGroupIDs pages group IDs in key order.
func (d *dcaOrderImpl) GetGroupIDs(offset int, count int) ([]string, error) {
	if offset < 0 || count <= 0 {
		return []string{}, nil
	}

	groupIDs := []string{}
	d.store.GetGroups().IterateByOffset(offset, count, func(key string, _ any) bool {
		groupIDs = append(groupIDs, key)
		return false
	})

	return groupIDs, nil
}

// GetExecutableGroups lists copies of due groups after the cursor entry.
// The schedule index is ordered by next execution timestamp,
// so the scan stops at the first group that is not yet due.
// Pools are not quoted and the price guard is not evaluated;
// a listed round may still revert. Nothing is listed while rounds are halted.
func (d *dcaOrderImpl) GetExecutableGroups(cursor string, count int) ([]*pdca.Group, error) {
	if count <= 0 {
		return []*pdca.Group{}, nil
	}

	start, err := pdca.ParseScheduleCursor(cursor)
	if err != nil {
		return nil, makeErrorWithDetails(errInvalidCursor, cursor)
	}

	// Rounds cannot run while execution or withdrawals are halted.
	if isExecutionHalted() {
		return []*pdca.Group{}, nil
	}

	currentTimestamp := time.Now().Unix()
	groupIDs := []string{}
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

// GetExecutionLogs returns copies of up to count of a group's unreleased
// execution logs, oldest first: executed rounds not yet released by a
// claim, then the allocated rounds still to run.
func (d *dcaOrderImpl) GetExecutionLogs(groupID string, count int) ([]*pdca.ExecutionLog, error) {
	group, err := d.getGroup(groupID)
	if err != nil {
		return nil, err
	}

	if count <= 0 {
		return []*pdca.ExecutionLog{}, nil
	}

	return group.ExecutionLogs(count), nil
}

// GetPendingProtocolFeeAmount returns the protocol fee of tokenPath
// held by this realm until the protocol fee realm accepts it.
func (d *dcaOrderImpl) GetPendingProtocolFeeAmount(tokenPath string) int64 {
	return getPendingProtocolFeeAmount(d.store.GetPendingProtocolFees(), tokenPath)
}

// GetPendingCreationFeeAmount returns the creation fee of tokenPath
// prepaid by orders and not yet withdrawn.
func (d *dcaOrderImpl) GetPendingCreationFeeAmount(tokenPath string) int64 {
	return getPendingCreationFeeAmount(d.store.GetPendingCreationFees(), tokenPath)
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
	amountIn := group.OrderAmount()
	executionFeeAmount, err := pdca.CalculateExecutionFeeAmount(amountIn, config.ExecutionFeeRate())
	if err != nil {
		panic(err.Error())
	}

	swapAmountIn := amountIn - executionFeeAmount
	protocolFeeRate := config.ProtocolFeeRate()
	selectedPoolPath := ""
	expectedAmountOut := int64(0)
	expectedProtocolFeeAmount := int64(0)
	candidateNodes := []*json.Node{}

	if amountIn > 0 {
		routerFeeRate := router.GetSwapFee()
		selectedPool, candidates := selectPool(config, group.InputToken(), group.OutputToken(), swapAmountIn, true)
		if selectedPool != nil {
			expectedAmountOut = deductRouterFee(selectedPool.quotedAmountOut, routerFeeRate)
			selectedPoolPath = selectedPool.poolPath

			expectedProtocolFeeAmount, err = pdca.CalculateProtocolFeeAmount(expectedAmountOut, protocolFeeRate)
			if err != nil {
				panic(makeErrorWithDetails(errInvalidProtocolFeeRate, err.Error()).Error())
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
		"groupId":                   json.StringNode("", group.ID()),
		"inputToken":                json.StringNode("", group.InputToken()),
		"outputToken":               json.StringNode("", group.OutputToken()),
		"amountIn":                  intNode(amountIn),
		"executionFeeAmount":        intNode(executionFeeAmount),
		"swapAmountIn":              intNode(swapAmountIn),
		"executable":                json.BoolNode("", isGroupExecutable(group, time.Now().Unix())),
		"selectedPool":              json.StringNode("", selectedPoolPath),
		"expectedAmountOut":         intNode(expectedAmountOut),
		"protocolFeeRate":           intNode(protocolFeeRate),
		"expectedProtocolFeeAmount": intNode(expectedProtocolFeeAmount),
		"expectedOrderAmountOut":    intNode(expectedAmountOut - expectedProtocolFeeAmount),
		"candidates":                json.ArrayNode("", candidateNodes),
	})
}

// calculateOwedAmount returns all output an order has accrued and not been paid.
func calculateOwedAmount(order *pdca.Order, group *pdca.Group) (*u256.Uint, error) {
	endAccumulatedX128, _, err := getOrderEndAccumulatedOutputPerAmountX128(order, group)
	if err != nil {
		return nil, err
	}

	owedAmount, err := pdca.CalculateOwedAmount(order.AmountPerExecution(), endAccumulatedX128, order.DebtX128())
	if err != nil {
		return nil, makeErrorWithDetails(errInvalidState, err.Error())
	}

	return owedAmount, nil
}

// calculateClaimableAmount returns what the next Claim pays,
// at most one int64 transfer.
func calculateClaimableAmount(order *pdca.Order, group *pdca.Group) (int64, error) {
	endAccumulatedX128, _, err := getOrderEndAccumulatedOutputPerAmountX128(order, group)
	if err != nil {
		return 0, err
	}

	payoutAmount, _, _, err := calculatePayoutAndDebt(order.AmountPerExecution(), endAccumulatedX128, order.DebtX128())
	return payoutAmount, err
}

// isGroupExecutable reports whether the schedule and the halts allow
// the group's next round now.
// Pools are not quoted and the price guard is not evaluated here.
func isGroupExecutable(group *pdca.Group, currentTimestamp int64) bool {
	return group.OrderAmount() > 0 && currentTimestamp >= group.NextExecutionTimestamp() && !isExecutionHalted()
}

// isExecutionHalted reports whether rounds are halted: ExecuteGroup reverts
// while the execute or the withdraw operation of DCA is halted.
func isExecutionHalted() bool {
	return halt.IsHalted(halt.TargetDCA, halt.OperationExecute) || halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw)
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
