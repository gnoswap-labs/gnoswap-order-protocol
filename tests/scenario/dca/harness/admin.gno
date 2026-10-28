package harness

import (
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
	Print("CONFIG", "executionFeeRate", rate)
}

func SetProtocolFeeRate(_ int, rlm realm, rate int64) {
	dca.SetProtocolFeeRate(cross(rlm), rate)
	protocolRate = rate
	Eq(rate, Config().ProtocolFeeRate())
	Print("CONFIG", "protocolFeeRate", rate)
}

func SetMinExecutionGapRate(_ int, rlm realm, rate int64) {
	dca.SetMinExecutionGapRate(cross(rlm), rate)
	gapRate = rate
	Eq(rate, Config().MinExecutionGapRate())
	Print("CONFIG", "minExecutionGapRate", rate)
}

func SetMaxClaimBatchSize(_ int, rlm realm, size int64) {
	dca.SetMaxClaimBatchSize(cross(rlm), size)
	maxClaimBatch = size
	Eq(size, Config().MaxClaimBatchSize())
	Print("CONFIG", "maxClaimBatchSize", size)
}

// SetProtocolFeeHalted switches GnoSwap's protocol fee collection halt.
// While it is on, the DCA protocol fee and the router fee stay pending.
func SetProtocolFeeHalted(_ int, rlm realm, halted bool) {
	gshalt.SetOperationStatus(cross(rlm), gshalt.OpTypeProtocolFee, halted)
	pfHalted = halted
	Print("HALT", "protocolFee", halted)
}

// Config returns a copy of the stored config.
func Config() *pdca.Config {
	return MustConfig(dca.GetConfig())
}
