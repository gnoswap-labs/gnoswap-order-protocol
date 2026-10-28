package limit

// BpsDenominator is 100% in basis points.
const BpsDenominator int64 = 10_000

// MaxSlippageBps is the largest slippage an order may allow (10%).
const MaxSlippageBps int64 = 1_000

// MaxProtocolFeeRate is the largest protocol fee rate, in basis points (10%).
const MaxProtocolFeeRate int64 = 1_000

// DefaultBPTreeFanout is the fanout of every limit-order B+tree.
const DefaultBPTreeFanout = 16
