package dca

// MaxProtocolFeeRate is the largest protocol fee rate, in basis points (100%).
const MaxProtocolFeeRate int64 = 10_000

// Config holds the DCA parameters.
type Config struct {
	minAmountPerExecution int64 // minimum input per execution
	maxExecutionCount     int64 // maximum executions per order

	// allowedIntervals lists the intervals new orders may use, ascending.
	allowedIntervals []int64

	maxClaimBatchSize int64 // most orders one ClaimGroupOrders call examines

	// protocolFeeRate is the share of each execution's output,
	// in basis points, sent to the protocol fee realm.
	protocolFeeRate int64
}

// NewConfig returns a config that allows allowedIntervals, which must be
// ascending. The slice is copied.
func NewConfig(minAmountPerExecution, maxExecutionCount int64, allowedIntervals []int64) *Config {
	return &Config{
		minAmountPerExecution: minAmountPerExecution,
		maxExecutionCount:     maxExecutionCount,
		allowedIntervals:      cloneInt64s(allowedIntervals),
		maxClaimBatchSize:     0,
		protocolFeeRate:       0,
	}
}

// Clone returns a deep copy of the config.
func (c *Config) Clone() *Config {
	return &Config{
		minAmountPerExecution: c.minAmountPerExecution,
		maxExecutionCount:     c.maxExecutionCount,
		allowedIntervals:      cloneInt64s(c.allowedIntervals),
		maxClaimBatchSize:     c.maxClaimBatchSize,
		protocolFeeRate:       c.protocolFeeRate,
	}
}

func (c *Config) MinAmountPerExecution() int64     { return c.minAmountPerExecution }
func (c *Config) SetMinAmountPerExecution(v int64) { c.minAmountPerExecution = v }

func (c *Config) MaxExecutionCount() int64     { return c.maxExecutionCount }
func (c *Config) SetMaxExecutionCount(v int64) { c.maxExecutionCount = v }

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
