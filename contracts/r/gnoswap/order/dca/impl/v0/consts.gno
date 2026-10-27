package impl

const (
	dcaBPTreeFanOut              int   = 16
	defaultMinAmountPerExecution int64 = 1
	defaultMaxExecutionCount     int64 = 10_000
	defaultMaxClaimBatchSize     int64 = 50
	defaultProtocolFeeRate       int64 = 0 // basis points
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
