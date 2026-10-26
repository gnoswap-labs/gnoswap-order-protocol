package dca

// Config holds governance-controlled DCA parameters.
type Config struct {
	creationFeeBps        int64 // prepaid at creation, bps of the total input
	executionFeeBps       int64 // paid to the executor per round, bps of its input
	minAmountPerExecution int64 // minimum input per round
	maxTotalExecutions    int64 // maximum rounds per order

	// allowedIntervals lists the intervals new orders may use, ascending.
	// Removing one only blocks new orders; existing groups keep running.
	allowedIntervals []int64

	// Execution guards.
	twapWindow         int64 // TWAP lookback in seconds; 0 disables the price guard
	maxTickDeviation   int64 // allowed |spot tick - TWAP tick|
	minExecutionGapBps int64 // min gap between a group's rounds, bps of interval

	maxSettleBatch int64 // most orders one SettleGroup call examines
}

// NewConfig returns a config that allows allowedIntervals, which must be
// ascending. The slice is copied.
func NewConfig(creationFeeBps, minAmountPerExecution, maxTotalExecutions int64, allowedIntervals []int64) *Config {
	return &Config{
		creationFeeBps:        creationFeeBps,
		minAmountPerExecution: minAmountPerExecution,
		maxExecutionCount:     maxExecutionCount,
		allowedIntervals:      cloneInt64s(allowedIntervals),
		slotSteps:             cloneInt64s(allowedIntervals),
		maxClaimBatchSize:     0,
		executionFeeRate:      0,
	}
}

// Clone returns a deep copy of the config.
func (c *Config) Clone() *Config {
	return &Config{
		minAmountPerExecution: c.minAmountPerExecution,
		maxExecutionCount:     c.maxExecutionCount,
		allowedIntervals:      cloneInt64s(c.allowedIntervals),
		slotSteps:             cloneInt64s(c.slotSteps),
		maxClaimBatchSize:     c.maxClaimBatchSize,
		executionFeeRate:      c.executionFeeRate,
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

func (c *Config) MaxSettleBatch() int64     { return c.maxSettleBatch }
func (c *Config) SetMaxSettleBatch(v int64) { c.maxSettleBatch = v }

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
