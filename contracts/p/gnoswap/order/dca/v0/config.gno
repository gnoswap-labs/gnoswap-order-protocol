package dca

// Config holds the DCA parameters.
type Config struct {
	minAmountPerExecution int64 // minimum input per round
	maxTotalExecutions    int64 // maximum rounds per order

	// allowedIntervals lists the intervals new orders may use, ascending.
	allowedIntervals []int64

	maxSettleBatch int64 // most orders one SettleGroup call examines
}

// NewConfig returns a config that allows allowedIntervals, which must be
// ascending. The slice is copied.
func NewConfig(minAmountPerExecution, maxTotalExecutions int64, allowedIntervals []int64) *Config {
	return &Config{
		minAmountPerExecution: minAmountPerExecution,
		maxTotalExecutions:    maxTotalExecutions,
		allowedIntervals:      cloneInt64s(allowedIntervals),
	}
}

func (c *Config) MinAmountPerExecution() int64     { return c.minAmountPerExecution }
func (c *Config) SetMinAmountPerExecution(v int64) { c.minAmountPerExecution = v }

func (c *Config) MaxTotalExecutions() int64     { return c.maxTotalExecutions }
func (c *Config) SetMaxTotalExecutions(v int64) { c.maxTotalExecutions = v }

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
