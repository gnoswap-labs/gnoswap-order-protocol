package harness

import (
	"strconv"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
)

// CheckAll checks the realm against the model:
//   - per token: escrow == pending creation fees + input of the unexecuted
//     rounds of active orders + output credited - output paid + pending
//     protocol fees
//   - every group's round, orderAmount, active count, accumulator, and
//     next execution time
//   - every active order's debt, claimed amount, claimable output, and
//     execution logs; finished orders are deleted
//   - paid never exceeds the output received, the escrow covers every
//     claim, and rounding dust stays bounded
func CheckAll() {
	unexecuted := map[string]int64{}
	credited := map[string]int64{}
	owed := map[string]int64{}
	settlements := int64(0)
	rounds := int64(0)

	for _, g := range groupList {
		credited[g.OutputToken] += g.TotalOut
		rounds += int64(g.Round)

		group := MustGroup(dca.GetGroup(g.ID))
		Eq(g.Round, group.Round())
		Eq(g.OrderAmount(), group.OrderAmount())
		Eq(g.ActiveCount(), group.ActiveOrderCount())
		Eq(g.accs[g.Round].ToString(), group.AccumulatedOutputPerAmountX128().ToString())
		Eq(g.Next, group.NextExecutionTimestamp())
		Eq(g.SlotOffset, group.SlotOffset())

		for _, o := range g.Orders {
			settlements += o.Settled + 1

			if !o.Active {
				Ok(!OrderExists(o.ID), ufmt.Sprintf("finished order %d must be deleted", o.ID))
				CheckOrderDust(o)

				continue
			}

			order := MustOrder(dca.GetOrder(o.ID))
			Eq(o.debt.ToString(), order.DebtX128().ToString())
			Eq(o.Paid, int64(order.ClaimedAmount().Uint64()))
			Eq(o.LogCount(), order.ExecutionLogCount())
			checkLogs(o)

			amount := o.Owed()
			Eq(amount, dca.GetClaimableAmount(o.ID))
			owed[g.OutputToken] += amount

			if !o.Ended() {
				unexecuted[g.InputToken] += o.Ape * int64(o.End-g.Round)
			}
		}
	}

	for _, token := range tokens {
		Eq(creationFees[token], dca.GetPendingCreationFeeAmount(token))
		Eq(pendingPF[token], dca.GetPendingProtocolFeeAmount(token))
		Eq(creationFees[token]+unexecuted[token]+credited[token]-paid[token]+pendingPF[token], Escrow(token))

		Ok(paid[token] <= credited[token], "paid more than the rounds received in "+token)

		dust := credited[token] - paid[token] - owed[token]
		Ok(dust >= 0, "escrow cannot cover the claims in "+token+": dust "+strconv.FormatInt(dust, 10))
		Ok(dust <= settlements+rounds, ufmt.Sprintf("dust %d in %s exceeds bound %d", dust, token, settlements+rounds))
	}
}

// checkLogs checks that an order's unreleased logs are exactly its rounds
// after the last release, each selling its amountPerExecution.
func checkLogs(o *Order) {
	logs := ExecutionLogs(o.ID)
	Eq(int(o.LogCount()), len(logs))

	for i, l := range logs {
		Eq(o.Released+uint64(i)+1, l.Round())
		Eq(o.Ape, l.AmountIn())
	}
}

// CheckOrderDust bounds a finished order's total output by the pro-rata
// floor sum of its rounds: at most one unit lost per settlement below it,
// and less than one unit per round above it.
func CheckOrderDust(o *Order) {
	Ok(o.Paid <= o.FloorSum+o.Rounds, ufmt.Sprintf("order %d paid %d above pro-rata %d", o.ID, o.Paid, o.FloorSum))
	Ok(o.Paid >= o.FloorSum-o.Settled-1, ufmt.Sprintf("order %d paid %d below pro-rata %d", o.ID, o.Paid, o.FloorSum))
}
