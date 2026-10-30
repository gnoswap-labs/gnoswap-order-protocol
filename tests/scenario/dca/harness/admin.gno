package harness

import (
	"strconv"

	pdca "gno.land/p/gnoswap/order/dca/v0"

	gshalt "gno.land/r/gnoswap/halt/v1"
	dca "gno.land/r/gnoswap/order/dca"
)

// The setters below are called as admin; they update the realm and the
// model together and check the stored config.

func SetExecutionFeeRate(_ int, rlm realm, rate int64) {
	dca.SetExecutionFeeRate(cross(rlm), rate)
	executionRate = rate
	Eq(rate, Config().ExecutionFeeRate())
	Info("SetExecutionFeeRate " + itoa(rate) + " bps")
}

func SetMinExecutionGapRate(_ int, rlm realm, rate int64) {
	dca.SetMinExecutionGapRate(cross(rlm), rate)
	gapRate = rate
	Eq(rate, Config().MinExecutionGapRate())
	Info("SetMinExecutionGapRate " + itoa(rate) + " bps")
}

func SetMaxClaimBatchSize(_ int, rlm realm, size int64) {
	dca.SetMaxClaimBatchSize(cross(rlm), size)
	maxClaimBatch = size
	Eq(size, Config().MaxClaimBatchSize())
	Info("SetMaxClaimBatchSize " + itoa(size))
}

// SetProtocolFeeHalted switches GnoSwap's protocol fee collection halt.
// While it is on, the DCA execution fee and the router fee stay pending.
func SetProtocolFeeHalted(_ int, rlm realm, halted bool) {
	gshalt.SetOperationStatus(cross(rlm), gshalt.OpTypeProtocolFee, halted)
	pfHalted = halted
	Info("GnoSwap protocol fee halt " + strconv.FormatBool(halted))
}

// Config returns a copy of the stored config.
func Config() *pdca.Config {
	return dca.GetConfig()
}
