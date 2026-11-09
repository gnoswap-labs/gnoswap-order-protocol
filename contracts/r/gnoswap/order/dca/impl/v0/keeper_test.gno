package impl

import (
	"testing"

	"gno.land/p/gnoswap/order/access/manager/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/onbloc/foo"
)

// keeperGroupID is the minute group of the entry-point tests.
const keeperGroupID = "gno.land/r/onbloc/foo.FOO:gno.land/r/onbloc/bar.BAR:60:0"

// restrictRounds assigns ExecuteGroup on the implementation path to role,
// as admin or governance does on the proxy path.
func restrictRounds(cur realm, role manager.RoleId) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorExecuteGroup, role)
}

// resetKeeperWiring makes rounds public again and clears the memberships
// and the closed flag the keeper tests set.
func resetKeeperWiring(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorExecuteGroup, manager.PublicRole)
	keeper.SetTargetClosed(cross(cur), testEscrowPath, false)
	keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, testKeeperAddr)
	keeper.RevokeRole(cross(cur), keeper.LimitKeeperRole, testKeeperAddr)
}

func TestExecuteGroupKeeperRoles(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name          string
		role          manager.RoleId // ExecuteGroup role on the implementation path
		grant         manager.RoleId // role granted to testKeeperAddr, PublicRole for none
		closed        bool           // the implementation target is closed
		expectedError string
	}{
		{name: "public rounds run for anyone", role: manager.PublicRole, grant: manager.PublicRole},
		{name: "restricted rounds run for a DCA keeper", role: keeper.DCAKeeperRole, grant: keeper.DCAKeeperRole},
		{name: "restricted rounds reject a non-keeper", role: keeper.DCAKeeperRole, grant: manager.PublicRole, expectedError: errNotKeeper},
		{name: "restricted rounds reject a limit keeper", role: keeper.DCAKeeperRole, grant: keeper.LimitKeeperRole, expectedError: errNotKeeper},
		{name: "rounds restricted to limit keepers run for one", role: keeper.LimitKeeperRole, grant: keeper.LimitKeeperRole},
		{name: "a closed target rejects even public rounds", role: manager.PublicRole, grant: manager.PublicRole, closed: true, expectedError: errNotKeeper},
		{name: "a closed target rejects a keeper", role: keeper.DCAKeeperRole, grant: keeper.DCAKeeperRole, closed: true, expectedError: errNotKeeper},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			createFundedOrder(cur, d, testAliceAddr, 1000, 2)
			skipToDue(d, keeperGroupID)

			restrictRounds(cur, tt.role)

			if tt.grant != manager.PublicRole {
				keeper.GrantRole(cross(cur), tt.grant, testKeeperAddr)
			}

			if tt.closed {
				keeper.SetTargetClosed(cross(cur), testEscrowPath, true)
			}

			escrowBefore := foo.BalanceOf(testEscrowAddr)
			execute := func() {
				callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, keeperGroupID, 0, 0, 0) })
			}

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, execute)

				// Rejected before any effect: no round ran, nothing was sold.
				uassert.Equal(t, uint64(0), mustGroup(d, keeperGroupID).Round())
				uassert.Equal(t, escrowBefore, foo.BalanceOf(testEscrowAddr))
			} else {
				execute()
				markClock()
				uassert.Equal(t, uint64(1), mustGroup(d, keeperGroupID).Round())
			}

			resetKeeperWiring(cur)
		})
	}
}

func TestExecuteGroupKeeperCheckOrder(cur realm, t *testing.T) {
	tests := []struct {
		name             string
		groupID          string
		expectedAmountIn int64
		expectedError    string
	}{
		// Arguments are validated before the caller is checked.
		{name: "negative argument before the keeper check", groupID: "missing", expectedAmountIn: -1, expectedError: errInvalidAmount},
		// The caller is checked before the group is looked up.
		{name: "keeper check before the group lookup", groupID: "missing", expectedError: errNotKeeper},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			restrictRounds(cur, keeper.DCAKeeperRole)

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				callAs(cur, testMalloryAddr, func(_ int, rlm realm) {
					d.ExecuteGroup(0, rlm, tt.groupID, tt.expectedAmountIn, 0, 0)
				})
			})

			resetKeeperWiring(cur)
		})
	}
}

func TestExecuteGroupKeeperMembershipChanges(cur realm, t *testing.T) {
	ensureStack(cur)
	d := newTestDCAOrder(cur)
	createFundedOrder(cur, d, testAliceAddr, 1000, 3)

	restrictRounds(cur, keeper.DCAKeeperRole)
	keeper.GrantRole(cross(cur), keeper.DCAKeeperRole, testKeeperAddr)

	steps := []struct {
		name          string
		change        func(cur realm)
		expectedError string
		expectedRound uint64
	}{
		{name: "granted keeper runs round 1", expectedRound: 1},
		{
			name:          "revoked keeper is rejected",
			change:        func(cur realm) { keeper.RevokeRole(cross(cur), keeper.DCAKeeperRole, testKeeperAddr) },
			expectedError: errNotKeeper,
			expectedRound: 1,
		},
		{
			name: "rounds made public run again",
			change: func(cur realm) {
				keeper.SetTargetFunctionRole(cross(cur), testEscrowPath, keeper.SelectorExecuteGroup, manager.PublicRole)
			},
			expectedRound: 2,
		},
	}

	for _, step := range steps {
		if step.change != nil {
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))
			step.change(cur)
		}

		skipToDue(d, keeperGroupID)

		execute := func() {
			callAs(cur, testKeeperAddr, func(_ int, rlm realm) { d.ExecuteGroup(0, rlm, keeperGroupID, 0, 0, 0) })
		}

		if step.expectedError != "" {
			uassert.AbortsContains(t, cur, step.expectedError, execute, step.name)
		} else {
			execute()
			markClock()
		}

		uassert.Equal(t, step.expectedRound, mustGroup(d, keeperGroupID).Round(), step.name)
	}

	resetKeeperWiring(cur)
}

func TestClaimsStayPermissionlessWhenRoundsAreRestricted(cur realm, t *testing.T) {
	ensureStack(cur)

	tests := []struct {
		name  string
		claim func(cur realm, d *dcaOrderImpl, orderID uint64) int64
	}{
		{
			name: "Claim by a non-keeper",
			claim: func(cur realm, d *dcaOrderImpl, orderID uint64) int64 {
				claimed := int64(0)

				callAs(cur, testMalloryAddr, func(_ int, rlm realm) { claimed = d.Claim(0, rlm, orderID) })

				return claimed
			},
		},
		{
			name: "ClaimGroupOrders by a non-keeper",
			claim: func(cur realm, d *dcaOrderImpl, orderID uint64) int64 {
				count := 0

				callAs(cur, testMalloryAddr, func(_ int, rlm realm) {
					count, _ = d.ClaimGroupOrders(0, rlm, keeperGroupID, 0, 10)
				})

				return int64(count)
			},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			d := newTestDCAOrder(cur)
			orderID := createFundedOrder(cur, d, testAliceAddr, 1000, 2)
			executeDue(cur, d, keeperGroupID)
			restrictRounds(cur, keeper.DCAKeeperRole)

			uassert.True(t, tt.claim(cur, d, orderID) > 0)
			uassert.Equal(t, int64(0), d.GetClaimableAmount(orderID))

			resetKeeperWiring(cur)
		})
	}
}

func TestDeploymentRestrictsDCARounds(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		caller   address
		expected bool
	}{
		{name: "a user is not a keeper", caller: testMalloryAddr, expected: false},
		{name: "an order owner is not a keeper", caller: testAliceAddr, expected: false},
	}

	// The proxy path is wired to DCAKeeperRole at deployment. Unit tests run
	// rounds through the proxy and make it public (ensurePublicRounds), so
	// restore the deployment wiring first; the keeper realm's own tests check
	// the deployment state itself.
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	keeper.SetTargetFunctionRole(cross(cur), keeper.DCATarget, keeper.SelectorExecuteGroup, keeper.DCAKeeperRole)
	uassert.Equal(t, keeper.DCAKeeperRole.Uint64(), keeper.GetTargetFunctionRole(keeper.DCATarget, keeper.SelectorExecuteGroup).Uint64())

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, keeper.IsAuthorized(keeper.DCATarget, keeper.SelectorExecuteGroup, tt.caller))
		})
	}
}
