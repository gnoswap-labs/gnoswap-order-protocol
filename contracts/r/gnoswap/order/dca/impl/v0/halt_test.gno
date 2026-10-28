package impl

import (
	"strings"
	"testing"
	"time"

	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/halt"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

// haltGroupID is the minute group of the halt tests.
const haltGroupID = "gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0"

// orderHalt is an order halt switch: a target and an operation.
type orderHalt struct {
	target    string
	operation string
}

// setOrderHalts turns the order halt switches on or off as admin.
// (setHalted toggles the GnoSwap protocol fee halt, another realm.)
func setOrderHalts(cur realm, switches []orderHalt, isHalted bool) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))

	for _, s := range switches {
		halt.SetHalted(cross(cur), s.target, s.operation, isHalted)
	}
}

// haltCases lists every switch that can affect DCA, and one that cannot.
func haltCases() []struct {
	name     string
	switches []orderHalt
} {
	return []struct {
		name     string
		switches []orderHalt
	}{
		{name: "nothing halted"},
		{name: "dca execute", switches: []orderHalt{{halt.TargetDCA, halt.OperationExecute}}},
		{name: "dca withdraw", switches: []orderHalt{{halt.TargetDCA, halt.OperationWithdraw}}},
		{name: "all execute", switches: []orderHalt{{halt.TargetAll, halt.OperationExecute}}},
		{name: "all withdraw", switches: []orderHalt{{halt.TargetAll, halt.OperationWithdraw}}},
		{name: "limit execute", switches: []orderHalt{{halt.TargetLimit, halt.OperationExecute}}},
		{name: "limit withdraw", switches: []orderHalt{{halt.TargetLimit, halt.OperationWithdraw}}},
	}
}

// haltsWithdraw and haltsExecute report whether switches halt the DCA
// withdraw or execute operation (on the dca or the all target).
func haltsWithdraw(switches []orderHalt) bool {
	for _, s := range switches {
		if s.operation == halt.OperationWithdraw && s.target != halt.TargetLimit {
			return true
		}
	}

	return false
}

func haltsExecute(switches []orderHalt) bool {
	for _, s := range switches {
		if s.operation == halt.OperationExecute && s.target != halt.TargetLimit {
			return true
		}
	}

	return false
}

// haltsRounds reports whether switches stop DCA rounds:
// rounds also stop while withdrawals are halted.
func haltsRounds(switches []orderHalt) bool {
	return haltsExecute(switches) || haltsWithdraw(switches)
}

// haltEntryPoint is a state-changing entry point under test.
// prepare runs before the halt is set; call runs the entry point.
type haltEntryPoint struct {
	name              string
	stoppedByExecute  bool // rejected while the execute operation is halted
	stoppedByWithdraw bool // rejected while the withdraw operation is halted
	prepare           func(cur realm, d *dcaOrderImpl, orderID uint64)
	call              func(cur realm, d *dcaOrderImpl, orderID uint64)
}

func haltEntryPoints() []haltEntryPoint {
	return []haltEntryPoint{
		{
			name:             "CreateOrder",
			stoppedByExecute: true,
			prepare:          func(cur realm, d *dcaOrderImpl, orderID uint64) { fund(cur, testBobAddr, 1000) },
			call: func(cur realm, d *dcaOrderImpl, orderID uint64) {
				callAs(cur, testBobAddr, func(_ int, rlm realm) {
					d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1000, 1)
				})
			},
		},
		{
			name:              "CancelOrder",
			stoppedByWithdraw: true,
			call: func(cur realm, d *dcaOrderImpl, orderID uint64) {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.CancelOrder(0, rlm, orderID) })
			},
		},
		{
			name:              "Claim",
			stoppedByWithdraw: true,
			call: func(cur realm, d *dcaOrderImpl, orderID uint64) {
				callAs(cur, testMalloryAddr, func(_ int, rlm realm) { d.Claim(0, rlm, orderID) })
			},
		},
		{
			name:              "ClaimGroupOrders",
			stoppedByWithdraw: true,
			call: func(cur realm, d *dcaOrderImpl, orderID uint64) {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ClaimGroupOrders(0, rlm, haltGroupID, 0, 10) })
			},
		},
		{
			name:              "ExecuteGroup",
			stoppedByExecute:  true,
			stoppedByWithdraw: true,
			prepare:           func(cur realm, d *dcaOrderImpl, orderID uint64) { skipToDue(d, haltGroupID) },
			call: func(cur realm, d *dcaOrderImpl, orderID uint64) {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, haltGroupID, 0, 0) })
				markClock()
			},
		},
		{
			name: "WithdrawCreationFee",
			call: func(cur realm, d *dcaOrderImpl, orderID uint64) {
				callAs(cur, testAdminAddr, func(_ int, rlm realm) { d.WithdrawCreationFee(0, rlm, testFooPath, testBobAddr, 1) })
			},
		},
	}
}

// haltState is the state a rejected call must leave untouched.
type haltState struct {
	escrowFoo   int64
	escrowBar   int64
	round       uint64
	orderAmount int64
	pendingFee  int64
	orderCount  int
}

func readHaltState(d *dcaOrderImpl) haltState {
	group := mustGroup(d, haltGroupID)

	return haltState{
		escrowFoo:   foo.BalanceOf(testImplAddr),
		escrowBar:   bar.BalanceOf(testImplAddr),
		round:       group.Round(),
		orderAmount: group.OrderAmount(),
		pendingFee:  d.GetPendingCreationFeeAmount(testFooPath),
		orderCount:  d.store.GetOrders().Size(),
	}
}

// newHaltFixture creates alice's 3-round order, runs round 1,
// and records a prepaid creation fee to withdraw.
func newHaltFixture(cur realm) (*dcaOrderImpl, uint64) {
	ensureStack(cur)

	d := newTestDCAOrder(cur)
	orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 3)
	executeDue(cur, d, haltGroupID)
	d.store.GetPendingCreationFees().Set(testFooPath, int64(5))

	return d, orderID
}

func TestEntryPointsUnderOrderHalts(cur realm, t *testing.T) {
	for _, entry := range haltEntryPoints() {
		for _, hc := range haltCases() {
			t.Run(entry.name+" / "+hc.name, func(cur realm, t *testing.T) {
				d, orderID := newHaltFixture(cur)
				if entry.prepare != nil {
					entry.prepare(cur, d, orderID)
				}

				setOrderHalts(cur, hc.switches, true)

				stopped := (entry.stoppedByExecute && haltsExecute(hc.switches)) ||
					(entry.stoppedByWithdraw && haltsWithdraw(hc.switches))
				before := readHaltState(d)

				if stopped {
					uassert.AbortsContains(t, cur, errHalted, func() { entry.call(cur, d, orderID) })

					after := readHaltState(d)
					uassert.Equal(t, before.escrowFoo, after.escrowFoo)
					uassert.Equal(t, before.escrowBar, after.escrowBar)
					uassert.Equal(t, before.round, after.round)
					uassert.Equal(t, before.orderAmount, after.orderAmount)
					uassert.Equal(t, before.pendingFee, after.pendingFee)
					uassert.Equal(t, before.orderCount, after.orderCount)
				} else {
					uassert.NotAborts(t, cur, func() { entry.call(cur, d, orderID) })
				}

				setOrderHalts(cur, hc.switches, false)
			})
		}
	}
}

func TestOrderHaltCheckedFirst(cur realm, t *testing.T) {
	tests := []struct {
		name      string
		operation string
		executing bool // the re-entrancy lock is held
		call      func(cur realm, d *dcaOrderImpl)
	}{
		{
			name:      "CreateOrder before the lock",
			operation: halt.OperationExecute,
			executing: true,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1000, 1) })
			},
		},
		{
			name:      "CreateOrder before argument checks",
			operation: halt.OperationExecute,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.CreateOrder(0, rlm, testFooPath, testFooPath, 7, -1, 0, 0) })
			},
		},
		{
			name:      "CancelOrder before the lock and the order lookup",
			operation: halt.OperationWithdraw,
			executing: true,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.CancelOrder(0, rlm, 404) })
			},
		},
		{
			name:      "Claim before the order lookup",
			operation: halt.OperationWithdraw,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testAliceAddr, func(_ int, rlm realm) { d.Claim(0, rlm, 404) })
			},
		},
		{
			name:      "ClaimGroupOrders before the lock and the page size check",
			operation: halt.OperationWithdraw,
			executing: true,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ClaimGroupOrders(0, rlm, "missing", 0, 0) })
			},
		},
		{
			name:      "ExecuteGroup under an execute halt before argument checks",
			operation: halt.OperationExecute,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, "missing", -1, -1) })
			},
		},
		{
			name:      "ExecuteGroup under a withdraw halt before the lock",
			operation: halt.OperationWithdraw,
			executing: true,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, "missing", 0, 0) })
			},
		},
		{
			name:      "WithdrawCreationFee before the caller and argument checks",
			operation: halt.OperationWithdraw,
			call: func(cur realm, d *dcaOrderImpl) {
				callAs(cur, testMalloryAddr, func(_ int, rlm realm) { d.WithdrawCreationFee(0, rlm, testFooPath, address(""), -1) })
			},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			switches := []orderHalt{{halt.TargetDCA, tt.operation}}
			setOrderHalts(cur, switches, true)

			if tt.executing {
				d.store.SetExecuting(0, cur, true)
			}

			uassert.AbortsContains(t, cur, errHalted, func() { tt.call(cur, d) })

			d.store.SetExecuting(0, cur, false)
			setOrderHalts(cur, switches, false)
		})
	}
}

func TestAdminSettersRunUnderOrderHalts(cur realm, t *testing.T) {
	everything := []orderHalt{
		{halt.TargetAll, halt.OperationExecute},
		{halt.TargetAll, halt.OperationWithdraw},
		{halt.TargetDCA, halt.OperationExecute},
		{halt.TargetDCA, halt.OperationWithdraw},
	}

	tests := []struct {
		name  string
		call  func(d *dcaOrderImpl, rlm realm)
		check func(d *dcaOrderImpl) bool
	}{
		{
			name:  "SetProtocolFeeRate",
			call:  func(d *dcaOrderImpl, rlm realm) { d.SetProtocolFeeRate(0, rlm, 30) },
			check: func(d *dcaOrderImpl) bool { return d.store.GetConfig().ProtocolFeeRate() == 30 },
		},
		{
			name:  "SetCreationFeeRate",
			call:  func(d *dcaOrderImpl, rlm realm) { d.SetCreationFeeRate(0, rlm, 30) },
			check: func(d *dcaOrderImpl) bool { return d.store.GetConfig().CreationFeeRate() == 30 },
		},
		{
			name:  "SetExecutionFeeRate",
			call:  func(d *dcaOrderImpl, rlm realm) { d.SetExecutionFeeRate(0, rlm, 10) },
			check: func(d *dcaOrderImpl) bool { return d.store.GetConfig().ExecutionFeeRate() == 10 },
		},
		{
			name: "SetOrderLimits",
			call: func(d *dcaOrderImpl, rlm realm) { d.SetOrderLimits(0, rlm, 7, 70) },
			check: func(d *dcaOrderImpl) bool {
				return d.store.GetConfig().MinAmountPerExecution() == 7 && d.store.GetConfig().MaxExecutionCount() == 70
			},
		},
		{
			name:  "AddAllowedInterval",
			call:  func(d *dcaOrderImpl, rlm realm) { d.AddAllowedInterval(0, rlm, 120) },
			check: func(d *dcaOrderImpl) bool { return d.store.GetConfig().IsAllowedInterval(120) },
		},
		{
			name:  "RemoveAllowedInterval",
			call:  func(d *dcaOrderImpl, rlm realm) { d.RemoveAllowedInterval(0, rlm, intervalMinute) },
			check: func(d *dcaOrderImpl) bool { return !d.store.GetConfig().IsAllowedInterval(intervalMinute) },
		},
		{
			name:  "SetMinExecutionGapRate",
			call:  func(d *dcaOrderImpl, rlm realm) { d.SetMinExecutionGapRate(0, rlm, 2_500) },
			check: func(d *dcaOrderImpl) bool { return d.store.GetConfig().MinExecutionGapRate() == 2_500 },
		},
		{
			name:  "SetMaxClaimBatchSize",
			call:  func(d *dcaOrderImpl, rlm realm) { d.SetMaxClaimBatchSize(0, rlm, 9) },
			check: func(d *dcaOrderImpl) bool { return d.store.GetConfig().MaxClaimBatchSize() == 9 },
		},
		{
			name:  "SetSlotStep",
			call:  func(d *dcaOrderImpl, rlm realm) { d.SetSlotStep(0, rlm, intervalDay, 30*intervalMinute) },
			check: func(d *dcaOrderImpl) bool { return d.store.GetConfig().SlotStep(intervalDay) == 30*intervalMinute },
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			setOrderHalts(cur, everything, true)

			callAs(cur, testAdminAddr, func(_ int, rlm realm) { tt.call(d, rlm) })
			uassert.True(t, tt.check(d))

			setOrderHalts(cur, everything, false)
		})
	}
}

func TestIsExecutionHalted(cur realm, t *testing.T) {
	for _, hc := range haltCases() {
		t.Run(hc.name, func(cur realm, t *testing.T) {
			setOrderHalts(cur, hc.switches, true)

			uassert.Equal(t, haltsRounds(hc.switches), isExecutionHalted())

			setOrderHalts(cur, hc.switches, false)
			uassert.False(t, isExecutionHalted())
		})
	}

	// Both operations halted at once.
	both := []orderHalt{{halt.TargetDCA, halt.OperationExecute}, {halt.TargetAll, halt.OperationWithdraw}}
	setOrderHalts(cur, both, true)
	uassert.True(t, isExecutionHalted())
	setOrderHalts(cur, both, false)
}

func TestExecutableGroupsUnderOrderHalts(cur realm, t *testing.T) {
	for _, hc := range haltCases() {
		t.Run(hc.name, func(cur realm, t *testing.T) {
			ensureStack(cur)

			d := newTestDCAOrder(cur)
			createFundedOrder(cur, d, testAliceAddr, 1000, 2)
			skipToDue(d, haltGroupID)

			setOrderHalts(cur, hc.switches, true)

			halted := haltsRounds(hc.switches)

			expectedCount := 1
			if halted {
				expectedCount = 0
			}

			groups, err := d.GetExecutableGroups("", 10)
			uassert.NoError(t, err)
			uassert.Equal(t, expectedCount, len(groups))

			quote := d.GetExecutionQuote(haltGroupID)
			uassert.True(t, strings.Contains(quote, `"executable":`+boolString(!halted)), quote)

			// A malformed cursor is still rejected while halted.
			_, err = d.GetExecutableGroups("garbage", 10)
			uassert.ErrorContains(t, err, errInvalidCursor)

			setOrderHalts(cur, hc.switches, false)

			// Listed again once the halt is lifted.
			groups, err = d.GetExecutableGroups("", 10)
			uassert.NoError(t, err)
			uassert.Equal(t, 1, len(groups))
			uassert.True(t, strings.Contains(d.GetExecutionQuote(haltGroupID), `"executable":true`))
			uassert.True(t, isGroupExecutable(mustGroup(d, haltGroupID), time.Now().Unix()))
		})
	}
}

func TestIsGroupExecutableUnderOrderHalts(cur realm, t *testing.T) {
	tests := []struct {
		name        string
		orderAmount int64
		due         bool
		switches    []orderHalt
		expected    bool
	}{
		{name: "due and not halted", orderAmount: 100, due: true, expected: true},
		{name: "due but rounds halted", orderAmount: 100, due: true, switches: []orderHalt{{halt.TargetDCA, halt.OperationExecute}}, expected: false},
		{name: "due but withdrawals halted", orderAmount: 100, due: true, switches: []orderHalt{{halt.TargetAll, halt.OperationWithdraw}}, expected: false},
		{name: "due and another target halted", orderAmount: 100, due: true, switches: []orderHalt{{halt.TargetLimit, halt.OperationExecute}}, expected: true},
		{name: "not due", orderAmount: 100, due: false, expected: false},
		{name: "idle", orderAmount: 0, due: true, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			group := newTestGroup() // next execution at 1_000
			group.SetOrderAmount(tt.orderAmount)

			now := int64(999)
			if tt.due {
				now = 1_000
			}

			setOrderHalts(cur, tt.switches, true)
			uassert.Equal(t, tt.expected, isGroupExecutable(group, now))
			setOrderHalts(cur, tt.switches, false)
		})
	}
}

func boolString(v bool) string {
	if v {
		return "true"
	}

	return "false"
}

func TestCreateOrderChecksExecuteHalt(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		switches      []orderHalt
		expectedError string // "" when the order is created
	}{
		{name: "dca execute rejects", switches: []orderHalt{{halt.TargetDCA, halt.OperationExecute}}, expectedError: "operation(execute)"},
		{name: "all execute rejects", switches: []orderHalt{{halt.TargetAll, halt.OperationExecute}}, expectedError: "operation(execute)"},
		{name: "dca withdraw allows", switches: []orderHalt{{halt.TargetDCA, halt.OperationWithdraw}}},
		{name: "all withdraw allows", switches: []orderHalt{{halt.TargetAll, halt.OperationWithdraw}}},
		{name: "limit execute allows", switches: []orderHalt{{halt.TargetLimit, halt.OperationExecute}}},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			ensureStack(cur)

			d := newTestDCAOrder(cur)
			fund(cur, testBobAddr, 1000)

			escrowBefore := foo.BalanceOf(testImplAddr)
			orderCountBefore := d.store.GetOrders().Size()

			setOrderHalts(cur, tt.switches, true)

			create := func() {
				callAs(cur, testBobAddr, func(_ int, rlm realm) {
					d.CreateOrder(0, rlm, testFooPath, testBarPath, intervalMinute, 0, 1000, 1)
				})
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, create)
				uassert.Equal(t, escrowBefore, foo.BalanceOf(testImplAddr))
				uassert.Equal(t, orderCountBefore, d.store.GetOrders().Size())
			} else {
				uassert.NotAborts(t, cur, create)
				uassert.Equal(t, escrowBefore+1000, foo.BalanceOf(testImplAddr))
				uassert.Equal(t, orderCountBefore+1, d.store.GetOrders().Size())
			}

			setOrderHalts(cur, tt.switches, false)
		})
	}
}
