package impl

const (
	// maxCreationFeeBps caps the prepaid creation fee at 10%.
	maxCreationFeeBps int64 = 1_000

	// maxExecutionFeeBps caps the per-round executor fee at 0.5%.
	maxExecutionFeeBps int64 = 50

	// hardMaxTotalExecutions bounds the configurable rounds per order.
	hardMaxTotalExecutions int64 = 1_000_000

	// Execution guard bounds.
	maxTwapWindow       int64 = 24 * 60 * 60
	maxTickDeviationCap int64 = 887_272 // MAX_TICK

	// Bounds of an allowed interval: one minute to one year.
	minIntervalBound int64 = 60
	maxIntervalBound int64 = 365 * 24 * 60 * 60

	// hardMaxSettleBatch bounds the configurable SettleGroup batch.
	hardMaxSettleBatch int64 = 500

	defaultCreationFeeBps        int64 = 0
	defaultExecutionFeeBps       int64 = 0
	defaultMinAmountPerExecution int64 = 1
	defaultMaxTotalExecutions    int64 = 10_000

	// Starting values for the execution guards; tune per deployment.
	defaultTwapWindow         int64 = 5 * 60
	defaultMaxTickDeviation   int64 = 200 // about 2%
	defaultMinExecutionGapBps int64 = 5_000
	defaultMaxSettleBatch     int64 = 50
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
