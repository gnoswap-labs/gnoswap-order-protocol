package limit_order_e2e

import (
	"chain"
	"strconv"
	"strings"
	"time"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	"gno.land/r/gnoswap/access/v1"
	protocolHalt "gno.land/r/gnoswap/halt/v1"
	"gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	pf "gno.land/r/gnoswap/protocol_fee"
	"gno.land/r/gnoswap/router"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	fooTokenPath = "gno.land/r/onbloc/foo.FOO"
	barTokenPath = "gno.land/r/onbloc/bar.BAR"
	adapterPkg   = "gno.land/r/gnoswap/limit_order_e2e"
	quoteRoute   = "100"
	poolFee      = 500
)

func Address() address {
	return chain.PackageAddress(adapterPkg)
}

func ExecuteOrder(cur realm, orderID uint64, amountIn int64, routeArr, quoteArr string) (int64, int64) {
	return limit.ExecuteOrder(cross(cur), orderID, amountIn, routeArr, quoteArr)
}

func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case len(parts) == 3 && parts[0] == "orders":
		cursor, message := parseUint("cursor", parts[1])
		if message != "" {
			return errorJSON(message)
		}
		limitCount, message := parseUint("limit", parts[2])
		if message != "" {
			return errorJSON(message)
		}
		if limitCount == 0 || limitCount > 100 {
			return errorJSON("limit must be between 1 and 100")
		}
		now := time.Now().Unix()
		encoded := make([]string, 0, int(limitCount))
		var nextCursor, lastID uint64
		limit.GetOrders().Iterate(plimit.OrderKey(cursor), "", func(_ string, value any) bool {
			order := value.(*plimit.Order)
			if order.ID() <= cursor {
				return false
			}
			if uint64(len(encoded)) == limitCount {
				nextCursor = lastID
				return true
			}
			encoded = append(encoded, formatOrder(order, now))
			lastID = order.ID()
			return false
		})
		return "{\"orders\":[" + strings.Join(encoded, ",") +
			"],\"nextCursor\":" + strconv.FormatUint(nextCursor, 10) +
			",\"now\":" + strconv.FormatInt(now, 10) + "}"

	case len(parts) == 2 && parts[0] == "order":
		id, message := parseUint("id", parts[1])
		if message != "" {
			return errorJSON(message)
		}
		order := limit.GetOrder(id)
		if order == nil {
			return "null"
		}
		return formatOrder(order, time.Now().Unix())

	case len(parts) == 3 && parts[0] == "quote":
		id, message := parseUint("id", parts[1])
		if message != "" {
			return quoteError(message)
		}
		amount, message := parseUint("amount", parts[2])
		if message != "" {
			return quoteError(message)
		}
		order := limit.GetOrder(id)
		if order == nil {
			return quoteError("order not found")
		}
		return quoteOrder(order, amount)

	case len(parts) == 2 && parts[0] == "balances":
		addr := address(parts[1])
		if !addr.IsValid() {
			return errorJSON("invalid address")
		}
		return "{\"foo\":" + strconv.FormatInt(foo.BalanceOf(addr), 10) +
			",\"bar\":" + strconv.FormatInt(bar.BalanceOf(addr), 10) + "}"

	case len(parts) == 5 && parts[0] == "custody":
		alice := address(parts[1])
		bob := address(parts[2])
		if !alice.IsValid() || !bob.IsValid() {
			return errorJSON("invalid owner address")
		}
		aliceOrderID, message := parseUint("aliceOrderID", parts[3])
		if message != "" {
			return errorJSON(message)
		}
		bobOrderID, message := parseUint("bobOrderID", parts[4])
		if message != "" {
			return errorJSON(message)
		}
		return formatCustodySnapshot(alice, bob, aliceOrderID, bobOrderID)

	case len(parts) == 4 && parts[0] == "allowance":
		owner := address(parts[2])
		spender := address(parts[3])
		if !owner.IsValid() || !spender.IsValid() {
			return errorJSON("invalid allowance address")
		}
		switch parts[1] {
		case "foo":
			return "{\"allowance\":" + strconv.FormatInt(foo.Allowance(owner, spender), 10) + "}"
		case "bar":
			return "{\"allowance\":" + strconv.FormatInt(bar.Allowance(owner, spender), 10) + "}"
		default:
			return errorJSON("token selector must be foo or bar")
		}

	case path == "info":
		return formatInfo()

	default:
		return errorJSON("unknown route")
	}
}

func quoteOrder(order *plimit.Order, amount uint64) string {
	route := order.TokenIn() + ":" + order.TokenOut() + ":" + strconv.Itoa(poolFee)
	amountIn, output, err := router.DrySwapRoute(
		order.TokenIn(), order.TokenOut(), strconv.FormatUint(amount, 10), "EXACT_IN", route, quoteRoute, "0",
	)
	if err != nil {
		return quoteError(err.Error())
	}
	parsedInput, err := strconv.ParseInt(amountIn, 10, 64)
	if err != nil || parsedInput < 0 || uint64(parsedInput) != amount {
		return quoteError("router returned an invalid exact-input amount: " + amountIn)
	}
	parsedOutput, err := strconv.ParseInt(output, 10, 64)
	if err != nil || parsedOutput < 0 {
		return quoteError("router returned an invalid output amount: " + output)
	}
	return "{\"amountIn\":" + strconv.FormatInt(parsedInput, 10) +
		",\"routerNetOutput\":" + strconv.FormatInt(parsedOutput, 10) +
		",\"routeArr\":" + strconv.Quote(route) +
		",\"quoteArr\":" + strconv.Quote(quoteRoute) +
		",\"error\":\"\"}"
}
func formatCustodySnapshot(alice, bob address, aliceOrderID, bobOrderID uint64) string {
	orders := limit.GetOrders()
	ownerOrders := limit.GetOrdersByOwner()
	routerAddress := access.MustGetAddress(prbac.ROLE_ROUTER.String())
	protocolFeeAddress := access.MustGetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	return "{" + strings.Join([]string{
		"\"fooCustody\":" + strconv.FormatInt(foo.BalanceOf(limit.Address()), 10),
		"\"barCustody\":" + strconv.FormatInt(bar.BalanceOf(limit.Address()), 10),
		"\"fooPendingExecutionFee\":" + strconv.FormatInt(limit.GetPendingExecutionFeeAmount(fooTokenPath), 10),
		"\"barPendingExecutionFee\":" + strconv.FormatInt(limit.GetPendingExecutionFeeAmount(barTokenPath), 10),
		"\"fooProtocolFeeDevOps\":" + strconv.FormatInt(pf.GetAccuTransferToDevOpsByTokenPath(fooTokenPath), 10),
		"\"fooProtocolFeeGovStaker\":" + strconv.FormatInt(pf.GetAccuTransferToGovStakerByTokenPath(fooTokenPath), 10),
		"\"barProtocolFeeDevOps\":" + strconv.FormatInt(pf.GetAccuTransferToDevOpsByTokenPath(barTokenPath), 10),
		"\"barProtocolFeeGovStaker\":" + strconv.FormatInt(pf.GetAccuTransferToGovStakerByTokenPath(barTokenPath), 10),
		"\"fooProtocolFeeBalance\":" + strconv.FormatInt(foo.BalanceOf(protocolFeeAddress), 10),
		"\"barProtocolFeeBalance\":" + strconv.FormatInt(bar.BalanceOf(protocolFeeAddress), 10),
		"\"globalIndexSize\":" + strconv.FormatInt(int64(orders.Size()), 10),
		"\"ownerIndexSize\":" + strconv.FormatInt(int64(ownerOrders.Size()), 10),
		"\"aliceGlobal\":" + strconv.FormatBool(orders.Has(plimit.OrderKey(aliceOrderID))),
		"\"bobGlobal\":" + strconv.FormatBool(orders.Has(plimit.OrderKey(bobOrderID))),
		"\"aliceOwner\":" + strconv.FormatBool(ownerOrders.Has(plimit.OwnerOrderKey(alice, aliceOrderID))),
		"\"bobOwner\":" + strconv.FormatBool(ownerOrders.Has(plimit.OwnerOrderKey(bob, bobOrderID))),
		"\"fooRouterAllowance\":" + strconv.FormatInt(foo.Allowance(limit.Address(), routerAddress), 10),
		"\"barRouterAllowance\":" + strconv.FormatInt(bar.Allowance(limit.Address(), routerAddress), 10),
		"\"fooProtocolFeeAllowance\":" + strconv.FormatInt(foo.Allowance(limit.Address(), protocolFeeAddress), 10),
		"\"barProtocolFeeAllowance\":" + strconv.FormatInt(bar.Allowance(limit.Address(), protocolFeeAddress), 10),
		"\"protocolFeeHalted\":" + strconv.FormatBool(protocolHalt.IsHaltedProtocolFee()),
	}, ",") + "}"
}

func formatOrder(order *plimit.Order, now int64) string {
	return "{" + strings.Join([]string{
		"\"id\":" + strconv.FormatUint(order.ID(), 10),
		"\"owner\":" + strconv.Quote(order.Owner().String()),
		"\"tokenIn\":" + strconv.Quote(order.TokenIn()),
		"\"tokenOut\":" + strconv.Quote(order.TokenOut()),
		"\"makingAmount\":" + strconv.FormatInt(order.MakingAmount(), 10),
		"\"takingAmount\":" + strconv.FormatInt(order.TakingAmount(), 10),
		"\"slippageBps\":" + strconv.FormatInt(order.SlippageBps(), 10),
		"\"executionFeeRate\":" + strconv.FormatInt(order.ExecutionFeeRate(), 10),
		"\"createdAt\":" + strconv.FormatInt(order.CreatedAt(), 10),
		"\"expiresAt\":" + strconv.FormatInt(order.ExpiresAt(), 10),
		"\"filledInput\":" + strconv.FormatInt(order.FilledInput(), 10),
		"\"refundedInput\":" + strconv.FormatInt(order.RefundedInput(), 10),
		"\"remainingInput\":" + strconv.FormatInt(order.RemainingInput(), 10),
		"\"grossOutput\":" + strconv.FormatInt(order.GrossOutput(), 10),
		"\"executionFee\":" + strconv.FormatInt(order.ExecutionFee(), 10),
		"\"status\":" + strconv.Quote(order.Status(now).String()),
	}, ",") + "}"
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
	config := limit.GetConfig()
	return "{" + strings.Join([]string{
		"\"fooPath\":" + strconv.Quote(fooTokenPath),
		"\"barPath\":" + strconv.Quote(barTokenPath),
		"\"poolPath\":" + strconv.Quote(pool.GetPoolPath(fooTokenPath, barTokenPath, poolFee)),
		"\"limitAddress\":" + strconv.Quote(limit.Address().String()),
		"\"escrow\":" + strconv.Quote(limit.Address().String()),
		"\"poolAddress\":" + strconv.Quote(poolAddress.String()),
		"\"routerAddress\":" + strconv.Quote(routerAddress.String()),
		"\"adapterAddress\":" + strconv.Quote(Address().String()),
		"\"poolCreationFee\":" + strconv.FormatInt(pool.GetPoolCreationFee(), 10),
		"\"executionFeeRate\":" + strconv.FormatInt(config.ExecutionFeeRate(), 10),
		"\"minOrderDuration\":" + strconv.FormatInt(config.MinOrderDuration(), 10),
		"\"maxOrderDuration\":" + strconv.FormatInt(config.MaxOrderDuration(), 10),
		"\"now\":" + strconv.FormatInt(time.Now().Unix(), 10),
	}, ",") + "}"
}

func parseUint(name, value string) (uint64, string) {
	parsed, err := strconv.ParseUint(value, 10, 64)
	if err != nil {
		return 0, name + " must be a base-10 uint64"
	}
	return parsed, ""
}

func errorJSON(message string) string {
	return "{\"error\":" + strconv.Quote(message) + "}"
}

func quoteError(message string) string {
	return "{\"amountIn\":0,\"routerNetOutput\":0,\"routeArr\":\"\",\"quoteArr\":\"\",\"error\":" + strconv.Quote(message) + "}"
}
