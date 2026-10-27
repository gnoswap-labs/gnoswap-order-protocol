package dca

// BasisPointDenominator is 100% in basis points, the denominator of every
// rate in basis points: protocolFeeRate, creationFeeRate, executionFeeRate,
// and minExecutionGapRate.
const BasisPointDenominator int64 = 10_000

// MaxProtocolFeeRate is the largest protocol fee rate, in basis points (100%).
const MaxProtocolFeeRate = BasisPointDenominator

// Config holds governance-controlled DCA parameters.
type Config struct {
	creationFeeRate       int64 // prepaid at creation, bps of the order input
	executionFeeRate      int64 // paid to the executor per round, bps of the round input
	minAmountPerExecution int64 // minimum input per execution
	maxExecutionCount     int64 // maximum executions per order

	// allowedIntervals lists the intervals new orders may use, ascending.
	// Removing one only blocks new orders; existing groups keep running.
	allowedIntervals []int64

	// Execution guards.
	twapWindowSeconds    int64 // TWAP lookback in seconds; 0 disables the price guard
	maxTwapTickDeviation int64 // allowed |spot tick - TWAP tick|
	minExecutionGapRate  int64 // min gap between a group's executions, bps of interval

	maxClaimBatchSize int64 // most orders one ClaimGroupOrders call examines

	// protocolFeeRate is the share of each execution's output,
	// in basis points, sent to the protocol fee realm.
	protocolFeeRate int64
}

// NewConfig returns a config that allows allowedIntervals, which must be
// ascending. The slice is copied. Fees and execution guards start disabled.
func NewConfig(minAmountPerExecution, maxExecutionCount int64, allowedIntervals []int64) *Config {
	return &Config{
		creationFeeRate:       0,
		executionFeeRate:      0,
		minAmountPerExecution: minAmountPerExecution,
		maxExecutionCount:     maxExecutionCount,
		allowedIntervals:      cloneInt64s(allowedIntervals),
		twapWindowSeconds:     0,
		maxTwapTickDeviation:  0,
		minExecutionGapRate:   0,
		maxClaimBatchSize:     0,
		protocolFeeRate:       0,
	}
}

// Clone returns a deep copy of the config.
func (c *Config) Clone() *Config {
	return &Config{
		creationFeeRate:       c.creationFeeRate,
		executionFeeRate:      c.executionFeeRate,
		minAmountPerExecution: c.minAmountPerExecution,
		maxExecutionCount:     c.maxExecutionCount,
		allowedIntervals:      cloneInt64s(c.allowedIntervals),
		twapWindowSeconds:     c.twapWindowSeconds,
		maxTwapTickDeviation:  c.maxTwapTickDeviation,
		minExecutionGapRate:   c.minExecutionGapRate,
		maxClaimBatchSize:     c.maxClaimBatchSize,
		protocolFeeRate:       c.protocolFeeRate,
	}
}

func (c *Config) CreationFeeRate() int64     { return c.creationFeeRate }
func (c *Config) SetCreationFeeRate(v int64) { c.creationFeeRate = v }

func (c *Config) MinAmountPerExecution() int64     { return c.minAmountPerExecution }
func (c *Config) SetMinAmountPerExecution(v int64) { c.minAmountPerExecution = v }

func (c *Config) MaxExecutionCount() int64     { return c.maxExecutionCount }
func (c *Config) SetMaxExecutionCount(v int64) { c.maxExecutionCount = v }

func (c *Config) ExecutionFeeRate() int64     { return c.executionFeeRate }
func (c *Config) SetExecutionFeeRate(v int64) { c.executionFeeRate = v }

func (c *Config) TwapWindowSeconds() int64     { return c.twapWindowSeconds }
func (c *Config) SetTwapWindowSeconds(v int64) { c.twapWindowSeconds = v }

func (c *Config) MaxTwapTickDeviation() int64     { return c.maxTwapTickDeviation }
func (c *Config) SetMaxTwapTickDeviation(v int64) { c.maxTwapTickDeviation = v }

func (c *Config) MinExecutionGapRate() int64     { return c.minExecutionGapRate }
func (c *Config) SetMinExecutionGapRate(v int64) { c.minExecutionGapRate = v }

func (c *Config) MaxClaimBatchSize() int64     { return c.maxClaimBatchSize }
func (c *Config) SetMaxClaimBatchSize(v int64) { c.maxClaimBatchSize = v }

func (c *Config) ProtocolFeeRate() int64 { return c.protocolFeeRate }

// SetProtocolFeeRate sets the protocol fee rate in basis points.
// It returns ErrInvalidInput outside [0, MaxProtocolFeeRate].
func (c *Config) SetProtocolFeeRate(v int64) error {
	if v < 0 || v > MaxProtocolFeeRate {
		return ErrInvalidInput
	}

	c.protocolFeeRate = v

	return nil
}

// AllowedIntervals returns a copy of the allowed intervals, ascending.
func (c *Config) AllowedIntervals() []int64 {
	return cloneInt64s(c.allowedIntervals)
}

// IsAllowedInterval reports whether new orders may use interval.
func (c *Config) IsAllowedInterval(interval int64) bool {
	return c.intervalIndex(interval) >= 0
}

// AddAllowedInterval allows interval, keeping the list ascending.
func (c *Config) AddAllowedInterval(interval int64) error {
	if c.IsAllowedInterval(interval) {
		return ErrIntervalExists
	}

	i := 0
	for i < len(c.allowedIntervals) && c.allowedIntervals[i] < interval {
		i++
	}

	next := make([]int64, 0, len(c.allowedIntervals)+1)
	next = append(next, c.allowedIntervals[:i]...)
	next = append(next, interval)
	next = append(next, c.allowedIntervals[i:]...)
	c.allowedIntervals = next

	return nil
}

// RemoveAllowedInterval disallows interval for new orders.
func (c *Config) RemoveAllowedInterval(interval int64) error {
	i := c.intervalIndex(interval)
	if i < 0 {
		return ErrIntervalNotFound
	}

	next := make([]int64, 0, len(c.allowedIntervals)-1)
	next = append(next, c.allowedIntervals[:i]...)
	next = append(next, c.allowedIntervals[i+1:]...)
	c.allowedIntervals = next

	return nil
}

func (c *Config) intervalIndex(interval int64) int {
	for i, v := range c.allowedIntervals {
		if v == interval {
			return i
		}
	}

	return -1
}

func cloneInt64s(values []int64) []int64 {
	out := make([]int64, len(values))
	copy(out, values)
	return out
}
