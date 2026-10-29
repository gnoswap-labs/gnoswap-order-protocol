package impl

const (
	dcaBPTreeFanOut              int   = 16
	defaultMinAmountPerExecution int64 = 1
	defaultMaxExecutionCount     int64 = 1_000
	defaultMaxClaimBatchSize     int64 = 50
	defaultExecutionFeeRate      int64 = 15 // basis points, the router's default swap fee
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

// defaultSlotSteps returns the initial slot step of the intervals split
// into several slots: daily orders pick an hour, weekly and 30-day orders
// a day. A 30-day slot is a day of the 30-day cycle counted from the unix
// epoch, not a calendar date.
// Minute and hourly orders keep a single slot, offset 0: finer slots would
// split liquidity for little gain.
// Each slot is its own group, so the steps bound the groups per pair.
func defaultSlotSteps() map[int64]int64 {
	return map[int64]int64{
		intervalDay:   intervalHour,
		intervalWeek:  intervalDay,
		intervalMonth: intervalDay,
	}
}
