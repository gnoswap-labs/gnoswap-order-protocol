package impl

const (
	dcaBPTreeFanOut int = 16

	// maxCreationFeeBps caps the prepaid creation fee at 10%.
	maxCreationFeeBps int64 = 1_000

	// maxExecutionFeeBps caps the per-round executor fee at 0.5%.
	maxExecutionFeeBps int64 = 50

	// hardMaxExecutionCount bounds the configurable executions per order.
	hardMaxExecutionCount int64 = 1_000_000

	// Execution guard bounds.
	maxTwapWindow       int64 = 24 * 60 * 60
	maxTickDeviationCap int64 = 887_272 // MAX_TICK

	// Bounds of an allowed interval: one minute to one year.
	minIntervalBound int64 = 60
	maxIntervalBound int64 = 365 * 24 * 60 * 60

	// hardMaxClaimBatchSize bounds the configurable ClaimGroupOrders batch.
	hardMaxClaimBatchSize int64 = 500

	defaultCreationFeeBps        int64 = 0
	defaultExecutionFeeBps       int64 = 0
	defaultMinAmountPerExecution int64 = 1
	defaultMaxExecutionCount     int64 = 10_000
	defaultMaxClaimBatchSize     int64 = 50
	defaultProtocolFeeRate       int64 = 0 // basis points

	// Starting values for the execution guards; tune per deployment.
	defaultTwapWindow         int64 = 5 * 60
	defaultMaxTickDeviation   int64 = 200 // about 2%
	defaultMinExecutionGapBps int64 = 5_000
)

// Intervals new orders may use after deployment, in seconds.
// A month is a fixed 30 days, so every round in a group has the same length.
const (
	intervalMinute int64 = 60
	intervalHour   int64 = 60 * intervalMinute
	intervalDay    int64 = 24 * intervalHour
	intervalWeek   int64 = 7 * intervalDay
	intervalMonth  int64 = 30 * intervalDay
)

// defaultAllowedIntervals returns the initial allowed intervals, ascending.
func defaultAllowedIntervals() []int64 {
	return []int64{intervalMinute, intervalHour, intervalDay, intervalWeek, intervalMonth}
}
