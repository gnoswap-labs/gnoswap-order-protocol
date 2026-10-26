package limit

import (
	u256 "gno.land/p/gnoswap/uint256/v1"
)

// OrderStatus is the lifecycle state of a limit order.
type OrderStatus string

const (
	// OrderStatusActive: escrowed input remains and may be filled.
	OrderStatusActive OrderStatus = "ACTIVE"
	// OrderStatusExecuted: the whole input was filled.
	OrderStatusExecuted OrderStatus = "EXECUTED"
	// OrderStatusCancelled: cancelled by the owner; unfilled input was refunded.
	OrderStatusCancelled OrderStatus = "CANCELLED"
	// OrderStatusExpired: closed after its deadline; unfilled input was refunded.
	OrderStatusExpired OrderStatus = "EXPIRED"
)

func (s OrderStatus) String() string {
	return string(s)
}

// Order keeps the original net exchange ratio and the execution fee terms
// snapshotted at creation. grossOutput is already net of the Router fee.
// Execution fees are paid at each fill, but rounded on cumulative gross output
// so splitting cannot evade them. Every amount, including cumulative gross
// output, stays within MaxInt64.
type Order struct {
	id       uint64
	owner    address
	poolPath string
	tokenIn  string
	tokenOut string

	amountIn     int64
	minAmountOut int64
	slippageBps  int64
	feeBps       int64
	feeRecipient address

	status    OrderStatus
	createdAt int64
	expiredAt int64

	filledInput   int64
	refundedInput int64
	grossOutput   int64
	executionFee  int64
}

// NewOrder creates an active order. feeBps and feeRecipient are the
// execution fee terms snapshotted for the order's lifetime.
// Pool, token, and deadline policy are validated by the implementation.
func NewOrder(
	id uint64,
	owner address,
	poolPath string,
	tokenIn string,
	tokenOut string,
	amountIn int64,
	minAmountOut int64,
	slippageBps int64,
	feeBps int64,
	feeRecipient address,
	createdAt int64,
	expiredAt int64,
) (*Order, error) {
	if amountIn <= 0 {
		return nil, ErrInvalidAmountIn
	}
	if minAmountOut <= 0 {
		return nil, ErrInvalidMinAmountOut
	}
	if slippageBps < 0 || slippageBps > MaxSlippageBps {
		return nil, ErrInvalidSlippage
	}
	if !isValidFeeBps(feeBps) {
		return nil, ErrInvalidFeeBps
	}

	return &Order{
		id:           id,
		owner:        owner,
		poolPath:     poolPath,
		tokenIn:      tokenIn,
		tokenOut:     tokenOut,
		amountIn:     amountIn,
		minAmountOut: minAmountOut,
		slippageBps:  slippageBps,
		feeBps:       feeBps,
		feeRecipient: feeRecipient,
		status:       OrderStatusActive,
		createdAt:    createdAt,
		expiredAt:    expiredAt,
	}, nil
}

func (o *Order) ID() uint64              { return o.id }
func (o *Order) Owner() address          { return o.owner }
func (o *Order) PoolPath() string        { return o.poolPath }
func (o *Order) TokenIn() string         { return o.tokenIn }
func (o *Order) TokenOut() string        { return o.tokenOut }
func (o *Order) AmountIn() int64         { return o.amountIn }
func (o *Order) MinAmountOut() int64     { return o.minAmountOut }
func (o *Order) SlippageBps() int64      { return o.slippageBps }
func (o *Order) FeeBps() int64           { return o.feeBps }
func (o *Order) FeeRecipient() address   { return o.feeRecipient }
func (o *Order) Status() OrderStatus     { return o.status }
func (o *Order) CreatedAt() int64        { return o.createdAt }
func (o *Order) ExpiredAt() int64        { return o.expiredAt }
func (o *Order) FilledInput() int64      { return o.filledInput }
func (o *Order) RefundedInput() int64    { return o.refundedInput }
func (o *Order) GrossOutput() int64      { return o.grossOutput }
func (o *Order) ExecutionFee() int64     { return o.executionFee }
func (o *Order) SetStatus(v OrderStatus) { o.status = v }

// Clone returns a detached copy. Every field is a value, so the copy shares
// no mutable state with o.
func (o *Order) Clone() *Order {
	clone := *o
	return &clone
}

// RemainingInput returns escrowed input not yet filled or refunded.
func (o *Order) RemainingInput() int64 {
	return o.amountIn - o.filledInput - o.refundedInput
}

// IsExpired reports whether the deadline has passed at now.
func (o *Order) IsExpired(now int64) bool {
	return now >= o.expiredAt
}

// IsActive reports whether the order can accept a fill at now.
func (o *Order) IsActive(now int64) bool {
	return o.status == OrderStatusActive && !o.IsExpired(now) && o.RemainingInput() > 0
}

// MinimumUserOutput returns the owner-net output a fill of fillInput must
// deliver: the slippage-adjusted original ratio, rounded up.
func (o *Order) MinimumUserOutput(fillInput int64) (int64, error) {
	if fillInput <= 0 || fillInput > o.RemainingInput() {
		return 0, ErrInvalidFillAmount
	}

	return proportionalMinimumOutput(o.amountIn, o.minAmountOut, o.slippageBps, fillInput)
}

// GetMinimumOutput returns the exact minimum Router-net output needed by a
// fill of fillInput, including the next cumulative execution-fee rounding
// boundary. It returns ErrAmountOverflow when no fill could satisfy the
// minimum without cumulative gross output exceeding MaxInt64.
func (o *Order) GetMinimumOutput(fillInput int64) (int64, error) {
	minimum, err := o.MinimumUserOutput(fillInput)
	if err != nil {
		return 0, err
	}

	requiredNet := u256.NewUint(uint64(o.grossOutput - o.executionFee))
	requiredNet.Add(requiredNet, u256.NewUint(uint64(minimum)))

	requiredGross, err := requiredGrossOutput(requiredNet, o.feeBps)
	if err != nil {
		return 0, err
	}

	return requiredGross - o.grossOutput, nil
}

// ApplyFill records a fill of fillInput that produced routerNetOutput at now.
// It validates every quantity before changing any accounting; on error the
// order is unchanged. Filling the last input marks the order EXECUTED.
func (o *Order) ApplyFill(fillInput, routerNetOutput, now int64) error {
	if o.status != OrderStatusActive {
		return ErrOrderNotActive
	}
	if o.IsExpired(now) {
		return ErrOrderExpired
	}

	minimum, err := o.MinimumUserOutput(fillInput)
	if err != nil {
		return err
	}
	if routerNetOutput <= 0 {
		return ErrInsufficientOutput
	}
	if routerNetOutput > MaxInt64-o.grossOutput {
		return ErrAmountOverflow
	}

	gross := o.grossOutput + routerNetOutput
	fee, err := CumulativeExecutionFee(gross, o.feeBps)
	if err != nil {
		return err
	}
	if routerNetOutput-(fee-o.executionFee) < minimum {
		return ErrSlippageExceeded
	}

	o.filledInput += fillInput
	o.grossOutput = gross
	o.executionFee = fee
	if o.filledInput == o.amountIn {
		o.status = OrderStatusExecuted
	}

	return nil
}

// RefundInput consumes the remaining escrow exactly once and returns it,
// without pretending that refunded input was traded. Later calls return 0.
func (o *Order) RefundInput() int64 {
	remaining := o.RemainingInput()
	o.refundedInput += remaining
	return remaining
}
