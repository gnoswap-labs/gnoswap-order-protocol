package impl

const (
	dcaBPTreeFanOut int = 16

	// Fee rates are in basis points of pdca.BasisPointDenominator.
	// maxCreationFeeRate caps the prepaid creation fee at 10%.
	maxCreationFeeRate int64 = 1_000

	// maxExecutionFeeRate caps the per-execution executor fee at 0.5%.
	maxExecutionFeeRate int64 = 50

	// maxExecutionCountLimit bounds the configurable executions per order.
	maxExecutionCountLimit int64 = 1_000_000

	// Execution guard bounds.
	maxTwapWindowSeconds      int64 = 24 * 60 * 60
	maxTwapTickDeviationLimit int64 = 887_272 // MAX_TICK

	// Bounds of an allowed interval: one minute to one year.
	minAllowedInterval int64 = 60
	maxAllowedInterval int64 = 365 * 24 * 60 * 60

	// maxClaimBatchSizeLimit bounds the configurable ClaimGroupOrders batch.
	maxClaimBatchSizeLimit int64 = 500

	defaultCreationFeeRate       int64 = 0
	defaultExecutionFeeRate      int64 = 0
	defaultMinAmountPerExecution int64 = 1
	defaultMaxTotalExecutions    int64 = 10_000

	// Starting values for the execution guards; tune per deployment.
	defaultTwapWindowSeconds    int64 = 5 * 60
	defaultMaxTwapTickDeviation int64 = 200 // about 2%
	defaultMinExecutionGapRate  int64 = 5_000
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
