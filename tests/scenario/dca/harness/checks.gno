package harness

import (
	"strconv"

	ufmt "gno.land/p/nt/ufmt/v0"

	dca "gno.land/r/gnoswap/order/dca"
)

// CheckAll checks the realm against the model:
//   - per token: escrow == input of the unexecuted rounds of active orders
//   - output credited - output paid - execution fees forwarded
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
		Eq(g.MaxRate, group.MaxExecutionFeeRate())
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
			Eq(o.Fee, int64(order.ExecutionFeeAmount().Uint64()))
			Eq(o.Rate, order.ExecutionFeeRate())
			Eq(feeOf(o.Paid+o.Fee, o.Rate), o.Fee)
			Eq(o.LogCount(), order.ExecutionLogCount())
			checkLogs(o)

			Eq(o.Owed(), dca.GetClaimableAmount(o.ID))
			owed[g.OutputToken] += o.OwedGross()

			if !o.Ended() {
				unexecuted[g.InputToken] += o.Ape * int64(o.End-g.Round)
			}
		}
	}

	for _, token := range tokens {
		Eq(pendingPF[token], dca.GetPendingExecutionFeeAmount(token))
		Eq(charged[token]-forwarded[token], pendingPF[token])
		Eq(unexecuted[token]+credited[token]-paid[token]-forwarded[token], Escrow(token))

		Ok(paid[token]+charged[token] <= credited[token], "paid more than the rounds received in "+token)

		dust := credited[token] - paid[token] - charged[token] - owed[token]
		Ok(dust >= 0, "escrow cannot cover the claims in "+token+": dust "+strconv.FormatInt(dust, 10))
		Ok(dust <= settlements+rounds, ufmt.Sprintf("dust %d in %s exceeds bound %d", dust, token, settlements+rounds))
	}
}

// checkLogs checks that an order's unreleased logs are exactly the
// three-round blocks after the last release, each selling its
// amountPerExecution.
func checkLogs(o *Order) {
	logs := ExecutionLogs(o.ID)
	blocks := o.Logs()
	Eq(len(blocks), len(logs))

	for i, l := range logs {
		Eq(blocks[i].First, l.FirstRound())
		Eq(blocks[i].Last, l.LastRound())
		Eq(o.Ape, l.AmountIn())
	}
}

// CheckOrderDust bounds a finished order's total gross output (paid plus
// execution fee) by the pro-rata floor sum of its rounds: at most one unit
// lost per settlement below it, and less than one unit per round above it.
// Its lifetime execution fee is exactly the fee of that gross output.
func CheckOrderDust(o *Order) {
	gross := o.Paid + o.Fee
	Ok(gross <= o.FloorSum+o.Rounds, ufmt.Sprintf("order %d paid %d above pro-rata %d", o.ID, gross, o.FloorSum))
	Ok(gross >= o.FloorSum-o.Settled-1, ufmt.Sprintf("order %d paid %d below pro-rata %d", o.ID, gross, o.FloorSum))
	Eq(feeOf(gross, o.Rate), o.Fee)
}
