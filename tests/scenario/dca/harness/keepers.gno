package harness

import (
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
)

// RoundState is what a round changes in the realm: balances of the escrow
// and protocol_fee in both tokens, the pending execution fees, and the
// group's round and schedule.
type RoundState struct {
	EscrowIn, EscrowOut     int64
	ProtocolFeeOut          int64
	PendingIn, PendingOut   int64
	Round                   uint64
	NextExecutionTimestamp  int64
	OrderAmount             int64
	CallerIn, CallerOut     int64
	caller                  address
	inputToken, outputToken string
}

// ReadRoundState reads the round state of a group, with caller's balances.
func ReadRoundState(groupID string, caller address) RoundState {
	g := ModelGroup(groupID)
	group := MustGroup(dca.GetGroup(groupID))

	return RoundState{
		EscrowIn:               Escrow(g.InputToken),
		EscrowOut:              Escrow(g.OutputToken),
		ProtocolFeeOut:         BalanceOf(g.OutputToken, ProtocolFeeAddr),
		PendingIn:              dca.GetPendingExecutionFeeAmount(g.InputToken),
		PendingOut:             dca.GetPendingExecutionFeeAmount(g.OutputToken),
		Round:                  group.Round(),
		NextExecutionTimestamp: group.NextExecutionTimestamp(),
		OrderAmount:            group.OrderAmount(),
		CallerIn:               BalanceOf(g.InputToken, caller),
		CallerOut:              BalanceOf(g.OutputToken, caller),
		caller:                 caller,
		inputToken:             g.InputToken,
		outputToken:            g.OutputToken,
	}
}

// EqRoundState checks that the realm still holds the round state s.
func EqRoundState(s RoundState, groupID string) {
	now := ReadRoundState(groupID, s.caller)
	Eq(s.EscrowIn, now.EscrowIn)
	Eq(s.EscrowOut, now.EscrowOut)
	Eq(s.ProtocolFeeOut, now.ProtocolFeeOut)
	Eq(s.PendingIn, now.PendingIn)
	Eq(s.PendingOut, now.PendingOut)
	Eq(s.Round, now.Round)
	Eq(s.NextExecutionTimestamp, now.NextExecutionTimestamp)
	Eq(s.OrderAmount, now.OrderAmount)
	Eq(s.CallerIn, now.CallerIn)
	Eq(s.CallerOut, now.CallerOut)
	CheckAll()
}

// RejectStaleRound, called as a keeper, submits ExecuteGroup with a stale
// expectedAmountIn / amountOutMin, checks that it reverts with substr, and
// that nothing a round changes moved.
func RejectStaleRound(_ int, rlm realm, groupID string, expectedAmountIn int64, amountOutMin int64, substr string) {
	before := ReadRoundState(groupID, rlm.Address())

	Info("ExecuteGroup " + Label(groupID) + " by " + Name(rlm.Address()))
	Detail("input", "expectedAmountIn "+itoa(expectedAmountIn)+", amountOutMin "+itoa(amountOutMin))
	Detail("group", "round "+utoa(before.Round)+", orderAmount "+Amount(before.OrderAmount, before.inputToken)+
		", next round at "+itoa(before.NextExecutionTimestamp)+", now "+itoa(Now()))
	Aborts(substr, func() {
		dca.ExecuteGroup(cross(rlm), groupID, expectedAmountIn, amountOutMin, 0)
	})
	EqRoundState(before, groupID)
	Detail("state", "unchanged: round "+utoa(before.Round)+", escrow "+Amount(before.EscrowIn, before.inputToken)+
		" / "+Amount(before.EscrowOut, before.outputToken)+", protocol_fee "+Amount(before.ProtocolFeeOut, before.outputToken)+
		", pending execution fee "+Amount(before.PendingOut, before.outputToken))
}

// RevokeKeeper, called as admin, revokes the DCA keeper role.
func RevokeKeeper(_ int, rlm realm, addr address) {
	keeper.RevokeRole(cross(rlm), keeper.DCAKeeperRole, addr)
	Ok(!keeper.HasRole(keeper.DCAKeeperRole, addr), "keeper role revoked")
	Info("RevokeRole DCAKeeperRole from " + Name(addr) + " by admin")
}
