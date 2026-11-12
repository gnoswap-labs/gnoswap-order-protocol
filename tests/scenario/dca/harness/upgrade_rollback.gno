package harness

import (
	"strings"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

// Snapshot renders every stored item an implementation switch must keep:
// the config, the pending execution fees, the protocol fee allowances, every
// group with its round, orderAmount, accumulator, schedule and maximum order
// fee rate, and every live order with its debt, claims, fee rate and fees,
// logs, claimable output and both indexes.
// Two snapshots compare equal when nothing stored changed.
func Snapshot() string {
	config := Config()
	s := ufmt.Sprintf("config fee %d minAmount %d maxCount %d gap %d batch %d intervals %s slotStep(day) %d\n",
		config.ExecutionFeeRate(), config.MinAmountPerExecution(), config.MaxExecutionCount(),
		config.MinExecutionGapRate(), config.MaxClaimBatchSize(), JoinInt64s(config.AllowedIntervals()), config.SlotStep(Day))
	s += ufmt.Sprintf("pending execution fee FOO %d BAR %d\n",
		dca.GetPendingExecutionFeeAmount(FooPath), dca.GetPendingExecutionFeeAmount(BarPath))
	s += ufmt.Sprintf("protocol fee allowance FOO %d BAR %d\n",
		foo.Allowance(dca.Address(), ProtocolFeeAddr), bar.Allowance(dca.Address(), ProtocolFeeAddr))
	s += "groups " + GroupIDs(100) + "\n"

	for _, gid := range strings.Split(GroupIDs(100), ",") {
		if gid == "" {
			continue
		}

		group := MustGroup(dca.GetGroup(gid))
		s += ufmt.Sprintf("group %s round %d amount %d acc %s next %d active %d marks %d max fee rate %d\n", gid, group.Round(),
			group.OrderAmount(), group.AccumulatedOutputPerAmountX128().ToString(), group.NextExecutionTimestamp(),
			group.ActiveOrderCount(), dca.GetGroupRoundMarks(gid).Size(), ParseInt(Field(dca.GetExecutionQuote(gid), "maxExecutionFeeRate")))

		for _, id := range dca.GetOrderIDsByGroup(gid, 0, 100) {
			o := MustOrder(dca.GetOrder(id))
			ownerIDs := dca.GetOrderIDsByOwner(o.Owner(), 0, 100)
			s += ufmt.Sprintf("  order %d owner %s ape %d rounds %d-%d debt %s claimed %s fee rate %d fee %s claimable %d owner orders %s\n",
				id, Name(o.Owner()), o.AmountPerExecution(), o.StartRound(), o.EndRound(), o.DebtX128().ToString(),
				o.ClaimedAmount().ToString(), o.ExecutionFeeRate(), o.ExecutionFeeAmount().ToString(),
				dca.GetClaimableAmount(id), JoinUint64s(ownerIDs))

			for _, l := range ExecutionLogs(id) {
				s += ufmt.Sprintf("    log %d-%d %d\n", l.FirstRound(), l.LastRound(), l.AmountIn())
			}
		}
	}

	return s
}

// ProtocolFeeAllowances returns the DCA realm's allowances to protocol_fee
// in FOO and BAR. They are zero between transactions: a forwarded fee is
// pulled in full and a failed forward withdraws its approval.
func ProtocolFeeAllowances() (int64, int64) {
	return foo.Allowance(dca.Address(), ProtocolFeeAddr), bar.Allowance(dca.Address(), ProtocolFeeAddr)
}
