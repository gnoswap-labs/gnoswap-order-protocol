package impl

import (
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/common"
)

// SetSlotStep sets the spacing of the slot offsets new orders may use
// at interval. Existing groups keep their slot.
// Admin or governance only.
func (d *dcaOrderImpl) SetSlotStep(_ int, rlm realm, interval int64, slotStep int64) {
	access.AssertIsRlmCurrent(0, rlm)
	common.AssertIsNotHandleNativeCoin()
	d.assertIsNotExecuting()

	prev := rlm.Previous()
	access.AssertIsAdminOrGovernance(prev.Address())

	config := d.store.GetConfig()
	assertIsAllowedInterval(config, interval)
	previousSlotStep := config.SlotStep(interval)

	if err := config.SetSlotStep(interval, slotStep); err != nil {
		panic(makeErrorWithDetails(
			errInvalidSlotStep,
			ufmt.Sprintf("slotStep(%d) must be a positive divisor of interval(%d)", slotStep, interval),
		).Error())
	}

	emitSlotStepChanged(prev.Address(), prev.PkgPath(), interval, previousSlotStep, slotStep)
}
