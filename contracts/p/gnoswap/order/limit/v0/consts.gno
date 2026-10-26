package limit

// BpsDenominator is 100% in basis points.
const BpsDenominator int64 = 10_000

// MaxInt64 is the largest value representable by a signed 64-bit integer.
const MaxInt64 int64 = 9223372036854775807

// MaxSlippageBps is the largest slippage an order may allow (10%).
const MaxSlippageBps int64 = 1_000

// MaxQueryCount caps the number of IDs one paginated getter returns.
const MaxQueryCount int = 100

// DefaultBPTreeFanout is the fanout of every limit-order B+tree.
const DefaultBPTreeFanout = 16
