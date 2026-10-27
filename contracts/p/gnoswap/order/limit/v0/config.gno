package limit

// Config holds governance-controlled limit-order parameters.
// Execution fee rates are snapshotted by each order;
// fee transfers use the global recipient.
type Config struct {
	executionFeeBps  int64   // snapshotted into each new order, bps of gross output
	feeRecipient     address // read from global config when an execution fee is transferred
	minOrderDuration int64   // shortest allowed expiredAt - createdAt, in seconds
	maxOrderDuration int64   // longest allowed expiredAt - createdAt, in seconds
	maxCleanupBatch  int64   // most orders one CleanupExpiredOrders call examines
}

// NewConfig returns a config with the given parameters.
// Bounds are enforced by the implementation that stores it.
func NewConfig(
	executionFeeBps int64,
	minOrderDuration int64,
	maxOrderDuration int64,
	maxCleanupBatch int64,
	feeRecipient address,
) *Config {
	return &Config{
		executionFeeBps:  executionFeeBps,
		feeRecipient:     feeRecipient,
		minOrderDuration: minOrderDuration,
		maxOrderDuration: maxOrderDuration,
		maxCleanupBatch:  maxCleanupBatch,
	}
}

func (c *Config) ExecutionFeeBps() int64     { return c.executionFeeBps }
func (c *Config) SetExecutionFeeBps(v int64) { c.executionFeeBps = v }

func (c *Config) FeeRecipient() address     { return c.feeRecipient }
func (c *Config) SetFeeRecipient(v address) { c.feeRecipient = v }

func (c *Config) MinOrderDuration() int64     { return c.minOrderDuration }
func (c *Config) SetMinOrderDuration(v int64) { c.minOrderDuration = v }

func (c *Config) MaxOrderDuration() int64     { return c.maxOrderDuration }
func (c *Config) SetMaxOrderDuration(v int64) { c.maxOrderDuration = v }

func (c *Config) MaxCleanupBatch() int64     { return c.maxCleanupBatch }
func (c *Config) SetMaxCleanupBatch(v int64) { c.maxCleanupBatch = v }
