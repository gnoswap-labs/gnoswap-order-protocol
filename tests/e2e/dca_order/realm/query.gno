// Package dca_order_e2e is a read-only E2E query realm. It renders DCA,
// halt, token and fee state as JSON so the Go runner can assert committed
// chain state without parsing qeval output. It holds no funds and no roles.
package dca_order_e2e

import (
	"strconv"
	"strings"
	"time"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/baz"
	"gno.land/r/onbloc/foo"
)

const (
	fooTokenPath = "gno.land/r/onbloc/foo.FOO"
	barTokenPath = "gno.land/r/onbloc/bar.BAR"
	bazTokenPath = "gno.land/r/onbloc/baz.BAZ"
)

func Render(path string) string {
	switch {
	case path == "info":
		return formatInfo()

	case path == "custody":
		return formatCustody()

	case path == "executable":
		groups, err := dca.GetExecutableGroups("", 50)
		if err != nil {
			return errorJSON(err.Error())
		}
		ids := make([]string, 0, len(groups))
		for _, group := range groups {
			ids = append(ids, strconv.Quote(group.ID()))
		}
		return "{\"groups\":[" + strings.Join(ids, ",") + "],\"now\":" + formatInt(time.Now().Unix()) + "}"

	case strings.HasPrefix(path, "balances/"):
		addr := address(strings.TrimPrefix(path, "balances/"))
		if !addr.IsValid() {
			return errorJSON("invalid address")
		}
		return formatBalances(addr)

	case strings.HasPrefix(path, "order/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "order/"), 10, 64)
		if err != nil {
			return errorJSON("order id must be a base-10 uint64")
		}
		order, err := dca.GetOrder(id)
		if err != nil {
			return "null"
		}
		return formatOrder(order)

	case strings.HasPrefix(path, "owner/"):
		addr := address(strings.TrimPrefix(path, "owner/"))
		if !addr.IsValid() {
			return errorJSON("invalid address")
		}
		ids := dca.GetOrderIDsByOwner(addr, 0, 100)
		encoded := make([]string, 0, len(ids))
		for _, id := range ids {
			encoded = append(encoded, strconv.FormatUint(id, 10))
		}
		return "{\"orderIds\":[" + strings.Join(encoded, ",") + "]}"

	case strings.HasPrefix(path, "group/"):
		group, err := dca.GetGroup(strings.TrimPrefix(path, "group/"))
		if err != nil {
			return "null"
		}
		return formatGroup(group)

	case strings.HasPrefix(path, "quote/"):
		quote := dca.GetExecutionQuote(strings.TrimPrefix(path, "quote/"))
		if quote == "" {
			return "null"
		}
		return quote

	default:
		return errorJSON("unknown route")
	}
}

func formatInfo() string {
	poolAddress, ok := access.GetAddress(prbac.ROLE_POOL.String())
	if !ok {
		return errorJSON("pool role address is not configured")
	}
	routerAddress, ok := access.GetAddress(prbac.ROLE_ROUTER.String())
	if !ok {
		return errorJSON("router role address is not configured")
	}
	protocolFeeAddress, ok := access.GetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	if !ok {
		return errorJSON("protocol fee role address is not configured")
	}
	config := dca.GetConfig()
	intervals := []string{}
	for _, interval := range config.AllowedIntervals() {
		intervals = append(intervals, formatInt(interval))
	}
	return "{" + strings.Join([]string{
		"\"dcaAddress\":" + strconv.Quote(dca.Address().String()),
		"\"implementation\":" + strconv.Quote(dca.GetImplementationPackagePath()),
		"\"poolAddress\":" + strconv.Quote(poolAddress.String()),
		"\"routerAddress\":" + strconv.Quote(routerAddress.String()),
		"\"protocolFeeAddress\":" + strconv.Quote(protocolFeeAddress.String()),
		"\"poolCreationFee\":" + formatInt(pool.GetPoolCreationFee()),
		"\"routerFeeRate\":" + strconv.FormatUint(router.GetSwapFee(), 10),
		"\"executionFeeRate\":" + formatInt(config.ExecutionFeeRate()),
		"\"minExecutionGapRate\":" + formatInt(config.MinExecutionGapRate()),
		"\"maxClaimBatchSize\":" + formatInt(config.MaxClaimBatchSize()),
		"\"allowedIntervals\":[" + strings.Join(intervals, ",") + "]",
		"\"now\":" + formatInt(time.Now().Unix()),
	}, ",") + "}"
}

// formatCustody reports everything the DCA realm holds or has delegated:
// escrowed input, unpaid output, pending execution fees, allowances left to
// the router or the protocol fee realm, and the halt switches.
func formatCustody() string {
	self := dca.Address()
	routerAddress := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	return "{" + strings.Join([]string{
		"\"balances\":" + formatBalances(self),
		"\"pendingExecutionFees\":{" + strings.Join([]string{
			"\"foo\":" + formatInt(dca.GetPendingExecutionFeeAmount(fooTokenPath)),
			"\"bar\":" + formatInt(dca.GetPendingExecutionFeeAmount(barTokenPath)),
			"\"baz\":" + formatInt(dca.GetPendingExecutionFeeAmount(bazTokenPath)),
		}, ",") + "}",
		"\"routerAllowances\":{" + strings.Join([]string{
			"\"foo\":" + formatInt(foo.Allowance(self, routerAddress)),
			"\"bar\":" + formatInt(bar.Allowance(self, routerAddress)),
			"\"baz\":" + formatInt(baz.Allowance(self, routerAddress)),
		}, ",") + "}",
		"\"protocolFeeAllowances\":{" + strings.Join([]string{
			"\"foo\":" + formatInt(foo.Allowance(self, protocolFeeAddress)),
			"\"bar\":" + formatInt(bar.Allowance(self, protocolFeeAddress)),
			"\"baz\":" + formatInt(baz.Allowance(self, protocolFeeAddress)),
		}, ",") + "}",
		"\"halt\":{" + strings.Join([]string{
			"\"dcaExecute\":" + strconv.FormatBool(halt.IsHalted(halt.TargetDCA, halt.OperationExecute)),
			"\"dcaWithdraw\":" + strconv.FormatBool(halt.IsHalted(halt.TargetDCA, halt.OperationWithdraw)),
			"\"limitExecute\":" + strconv.FormatBool(halt.IsHalted(halt.TargetLimit, halt.OperationExecute)),
			"\"limitWithdraw\":" + strconv.FormatBool(halt.IsHalted(halt.TargetLimit, halt.OperationWithdraw)),
		}, ",") + "}",
		"\"now\":" + formatInt(time.Now().Unix()),
	}, ",") + "}"
}

func formatBalances(addr address) string {
	return "{\"foo\":" + formatInt(foo.BalanceOf(addr)) +
		",\"bar\":" + formatInt(bar.BalanceOf(addr)) +
		",\"baz\":" + formatInt(baz.BalanceOf(addr)) + "}"
}

func formatOrder(order *pdca.Order) string {
	return "{" + strings.Join([]string{
		"\"id\":" + strconv.FormatUint(order.ID(), 10),
		"\"owner\":" + strconv.Quote(order.Owner().String()),
		"\"groupId\":" + strconv.Quote(order.GroupID()),
		"\"amountPerExecution\":" + formatInt(order.AmountPerExecution()),
		"\"executionCount\":" + formatInt(order.ExecutionCount()),
		"\"startRound\":" + strconv.FormatUint(order.StartRound(), 10),
		"\"endRound\":" + strconv.FormatUint(order.EndRound(), 10),
		"\"debtX128\":" + strconv.Quote(order.DebtX128().ToString()),
		"\"claimedAmount\":" + strconv.Quote(order.ClaimedAmount().ToString()),
		"\"claimableAmount\":" + formatInt(dca.GetClaimableAmount(order.ID())),
		"\"executionLogCount\":" + formatInt(order.ExecutionLogCount()),
	}, ",") + "}"
}

func formatGroup(group *pdca.Group) string {
	return "{" + strings.Join([]string{
		"\"id\":" + strconv.Quote(group.ID()),
		"\"inputToken\":" + strconv.Quote(group.InputToken()),
		"\"outputToken\":" + strconv.Quote(group.OutputToken()),
		"\"interval\":" + formatInt(group.Interval()),
		"\"slotOffset\":" + formatInt(group.SlotOffset()),
		"\"round\":" + strconv.FormatUint(group.Round(), 10),
		"\"orderAmount\":" + formatInt(group.OrderAmount()),
		"\"accumulatedOutputPerAmountX128\":" + strconv.Quote(group.AccumulatedOutputPerAmountX128().ToString()),
		"\"nextExecutionTimestamp\":" + formatInt(group.NextExecutionTimestamp()),
		"\"activeOrderCount\":" + formatInt(group.ActiveOrderCount()),
		"\"now\":" + formatInt(time.Now().Unix()),
	}, ",") + "}"
}

func formatInt(value int64) string {
	return strconv.FormatInt(value, 10)
}

func errorJSON(message string) string {
	return "{\"error\":" + strconv.Quote(message) + "}"
}
