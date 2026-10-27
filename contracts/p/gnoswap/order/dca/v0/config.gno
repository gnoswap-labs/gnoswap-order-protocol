package dca

// BpsDenominator is 100% in basis points.
const BpsDenominator int64 = 10_000

// MaxProtocolFeeRate is the largest protocol fee rate, in basis points (100%).
const MaxProtocolFeeRate int64 = 10_000

// Config holds governance-controlled DCA parameters.
type Config struct {
	creationFeeBps        int64 // prepaid at creation, bps of the total input
	executionFeeBps       int64 // paid to the executor per round, bps of its input
	minAmountPerExecution int64 // minimum input per execution
	maxExecutionCount     int64 // maximum executions per order

	// allowedIntervals lists the intervals new orders may use, ascending.
	// Removing one only blocks new orders; existing groups keep running.
	allowedIntervals []int64

	// Execution guards.
	twapWindow         int64 // TWAP lookback in seconds; 0 disables the price guard
	maxTickDeviation   int64 // allowed |spot tick - TWAP tick|
	minExecutionGapBps int64 // min gap between a group's rounds, bps of interval

	maxClaimBatchSize int64 // most orders one ClaimGroupOrders call examines

	// protocolFeeRate is the share of each execution's output,
	// in basis points, sent to the protocol fee realm.
	protocolFeeRate int64
}

// NewConfig returns a config that allows allowedIntervals, which must be
// ascending. The slice is copied.
func NewConfig(creationFeeBps, minAmountPerExecution, maxExecutionCount int64, allowedIntervals []int64) *Config {
	return &Config{
		creationFeeBps:        creationFeeBps,
		executionFeeBps:       0,
		minAmountPerExecution: minAmountPerExecution,
		maxExecutionCount:     maxExecutionCount,
		allowedIntervals:      cloneInt64s(allowedIntervals),
		twapWindow:            0,
		maxTickDeviation:      0,
		minExecutionGapBps:    0,
		maxClaimBatchSize:     0,
		protocolFeeRate:       0,
	}
}

// Clone returns a deep copy of the config.
func (c *Config) Clone() *Config {
	return &Config{
		creationFeeBps:        c.creationFeeBps,
		executionFeeBps:       c.executionFeeBps,
		minAmountPerExecution: c.minAmountPerExecution,
		maxExecutionCount:     c.maxExecutionCount,
		allowedIntervals:      cloneInt64s(c.allowedIntervals),
		twapWindow:            c.twapWindow,
		maxTickDeviation:      c.maxTickDeviation,
		minExecutionGapBps:    c.minExecutionGapBps,
		maxClaimBatchSize:     c.maxClaimBatchSize,
		protocolFeeRate:       c.protocolFeeRate,
	}
}

func (c *Config) CreationFeeBps() int64     { return c.creationFeeBps }
func (c *Config) SetCreationFeeBps(v int64) { c.creationFeeBps = v }

func (c *Config) MinAmountPerExecution() int64     { return c.minAmountPerExecution }
func (c *Config) SetMinAmountPerExecution(v int64) { c.minAmountPerExecution = v }

func (c *Config) MaxExecutionCount() int64     { return c.maxExecutionCount }
func (c *Config) SetMaxExecutionCount(v int64) { c.maxExecutionCount = v }

func (c *Config) ExecutionFeeBps() int64     { return c.executionFeeBps }
func (c *Config) SetExecutionFeeBps(v int64) { c.executionFeeBps = v }

func (c *Config) TwapWindow() int64     { return c.twapWindow }
func (c *Config) SetTwapWindow(v int64) { c.twapWindow = v }

func (c *Config) MaxTickDeviation() int64     { return c.maxTickDeviation }
func (c *Config) SetMaxTickDeviation(v int64) { c.maxTickDeviation = v }

func (c *Config) MinExecutionGapBps() int64     { return c.minExecutionGapBps }
func (c *Config) SetMinExecutionGapBps(v int64) { c.minExecutionGapBps = v }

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
