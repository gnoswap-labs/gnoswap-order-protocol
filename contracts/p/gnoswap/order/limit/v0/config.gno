package limit

// Config holds governance-controlled limit-order parameters.
// Protocol fee rates are snapshotted by each order.
type Config struct {
	protocolFeeRate     int64 // snapshotted into each new order, bps of gross output
	minOrderDuration    int64 // shortest allowed expiresAt - createdAt, in seconds
	maxOrderDuration    int64 // longest allowed expiresAt - createdAt, in seconds
	maxCleanupBatchSize int64 // most orders one CleanupExpiredOrders call examines
}

// NewConfig returns a config with the given parameters.
// Bounds are enforced by the implementation that stores it.
func NewConfig(
	protocolFeeRate int64,
	minOrderDuration int64,
	maxOrderDuration int64,
	maxCleanupBatchSize int64,
) *Config {
	return &Config{
		protocolFeeRate:     protocolFeeRate,
		minOrderDuration:    minOrderDuration,
		maxOrderDuration:    maxOrderDuration,
		maxCleanupBatchSize: maxCleanupBatchSize,
	}
}

func (c *Config) ProtocolFeeRate() int64 { return c.protocolFeeRate }

// SetProtocolFeeRate sets the protocol fee rate in basis points.
// It returns ErrInvalidProtocolFeeRate outside [0, MaxProtocolFeeRate].
func (c *Config) SetProtocolFeeRate(protocolFeeRate int64) error {
	if !isValidProtocolFeeRate(protocolFeeRate) {
		return ErrInvalidProtocolFeeRate
	}

	c.protocolFeeRate = protocolFeeRate

	return nil
}

func (c *Config) MinOrderDuration() int64     { return c.minOrderDuration }
func (c *Config) SetMinOrderDuration(v int64) { c.minOrderDuration = v }

func (c *Config) MaxOrderDuration() int64     { return c.maxOrderDuration }
func (c *Config) SetMaxOrderDuration(v int64) { c.maxOrderDuration = v }

func (c *Config) MaxCleanupBatchSize() int64 { return c.maxCleanupBatchSize }
func (c *Config) SetMaxCleanupBatchSize(maxCleanupBatchSize int64) {
	c.maxCleanupBatchSize = maxCleanupBatchSize
}
