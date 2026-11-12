package keeper

import (
	"strings"
	"testing"

	"gno.land/p/gnoswap/order/access/manager/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/rbac/v1" // registers the admin role
)

const (
	testTarget = "gno.land/r/gnoswap/order/test"

	// testUnregisteredRole is a role id no test registers.
	testUnregisteredRole manager.RoleId = 99
)

var (
	testAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	testMalloryAddr = testutils.TestAddress("mallory")
	testKeeperAddr  = testutils.TestAddress("keeper")
)

func TestDefaultRoles(t *testing.T) {
	tests := []struct {
		name          string
		role          manager.RoleId
		expectedLabel string
	}{
		{name: "dca keeper", role: DCAKeeperRole, expectedLabel: DCAKeeperLabel},
		{name: "limit keeper", role: LimitKeeperRole, expectedLabel: LimitKeeperLabel},
		{name: "whitelist manager", role: WhitelistManagerRole, expectedLabel: WhitelistManagerLabel},
		{name: "admin role is not registered", role: manager.AdminRole, expectedLabel: ""},
		{name: "unregistered role", role: testUnregisteredRole, expectedLabel: ""},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState()

			uassert.Equal(t, tt.expectedLabel, GetRoleLabel(tt.role))
		})
	}
}

func TestGetRolesJSON(t *testing.T) {
	tests := []struct {
		name     string
		labels   []string // custom roles added before the call
		expected string
	}{
		{
			name:     "deployment roles",
			expected: `[{"id":"1","label":"DCA_ORDER_KEEPER"},{"id":"2","label":"LIMIT_ORDER_KEEPER"},{"id":"3","label":"POOL_WHITELIST_MANAGER"}]`,
		},
		{
			name:     "with a custom role",
			labels:   []string{"LIQUIDATOR"},
			expected: `[{"id":"1","label":"DCA_ORDER_KEEPER"},{"id":"2","label":"LIMIT_ORDER_KEEPER"},{"id":"3","label":"POOL_WHITELIST_MANAGER"},{"id":"4","label":"LIQUIDATOR"}]`,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState()

			for _, label := range tt.labels {
				registerRole(nextCustomRoleId(), label)
			}

			uassert.Equal(t, tt.expected, GetRolesJSON())
		})
	}
}

func TestDefaultTargetFunctionRoles(t *testing.T) {
	tests := []struct {
		name     string
		target   string
		selector manager.Selector
		expected manager.RoleId
	}{
		{name: "dca rounds are restricted to dca keepers", target: DCATarget, selector: SelectorExecuteGroup, expected: DCAKeeperRole},
		{name: "dca force cancellations are restricted to dca keepers", target: DCATarget, selector: SelectorForceCancelOrder, expected: DCAKeeperRole},
		{name: "whitelist additions require whitelist managers", target: WhitelistTarget, selector: SelectorAddWhitelistedPool, expected: WhitelistManagerRole},
		{name: "whitelist removals require whitelist managers", target: WhitelistTarget, selector: SelectorRemoveWhitelistedPool, expected: WhitelistManagerRole},
		{name: "dca token minimums require whitelist managers", target: DCATarget, selector: SelectorSetTokenMinAmountPerExecution, expected: WhitelistManagerRole},
		{name: "dca price limits require whitelist managers", target: DCATarget, selector: SelectorSetPairPriceLimit, expected: WhitelistManagerRole},
		{name: "limit single-pool fills are restricted to limit keepers", target: LimitTarget, selector: SelectorExecuteOrder, expected: LimitKeeperRole},
		{name: "unassigned selector", target: DCATarget, selector: "ClaimGroupOrders", expected: manager.AdminRole},
		{name: "unknown target", target: testTarget, selector: SelectorExecuteGroup, expected: manager.AdminRole},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState()

			uassert.Equal(t, tt.expected.Uint64(), GetTargetFunctionRole(tt.target, tt.selector).Uint64())
		})
	}
}

func TestAddRole(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		label         string
		expectedRole  manager.RoleId
		expectedError string
	}{
		{name: "admin adds a custom role", caller: testAdminAddr, label: "LIQUIDATOR", expectedRole: WhitelistManagerRole + 1},
		{name: "max label length", caller: testAdminAddr, label: strings.Repeat("A", maxLabelLength), expectedRole: WhitelistManagerRole + 1},
		{name: "non-admin", caller: testMalloryAddr, label: "LIQUIDATOR", expectedError: "unauthorized"},
		{name: "empty label", caller: testAdminAddr, label: "", expectedError: errInvalidLabel},
		{name: "label too long", caller: testAdminAddr, label: strings.Repeat("A", maxLabelLength+1), expectedError: errInvalidLabel},
		{name: "label taken", caller: testAdminAddr, label: DCAKeeperLabel, expectedError: errInvalidLabel},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() { AddRole(cross(cur), tt.label) })
				return
			}

			role := AddRole(cross(cur), tt.label)
			uassert.Equal(t, tt.expectedRole.Uint64(), role.Uint64())
			uassert.Equal(t, tt.label, GetRoleLabel(role))

			// The custom role can be granted like the deployment roles.
			GrantRole(cross(cur), role, testKeeperAddr)
			uassert.True(t, HasRole(role, testKeeperAddr))
		})
	}
}

func TestSetRoleLabel(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		role          manager.RoleId
		label         string
		expectedError string
	}{
		{name: "admin relabels a role", caller: testAdminAddr, role: LimitKeeperRole, label: "LIMIT_KEEPER"},
		{name: "non-admin", caller: testMalloryAddr, role: LimitKeeperRole, label: "LIMIT_KEEPER", expectedError: "unauthorized"},
		{name: "unregistered role", caller: testAdminAddr, role: testUnregisteredRole, label: "LIMIT_KEEPER", expectedError: errInvalidRole},
		{name: "label taken", caller: testAdminAddr, role: LimitKeeperRole, label: DCAKeeperLabel, expectedError: errInvalidLabel},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() { SetRoleLabel(cross(cur), tt.role, tt.label) })
				return
			}

			SetRoleLabel(cross(cur), tt.role, tt.label)
			uassert.Equal(t, tt.label, GetRoleLabel(tt.role))
		})
	}
}

func TestGrantRole(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		role          manager.RoleId
		account       address
		granted       bool // already a member before the call
		expected      bool
		expectedError string
	}{
		{name: "admin grants a dca keeper", caller: testAdminAddr, role: DCAKeeperRole, account: testKeeperAddr, expected: true},
		{name: "admin grants a limit keeper", caller: testAdminAddr, role: LimitKeeperRole, account: testKeeperAddr, expected: true},
		{name: "existing member", caller: testAdminAddr, role: DCAKeeperRole, account: testKeeperAddr, granted: true, expected: false},
		{name: "non-admin", caller: testMalloryAddr, role: DCAKeeperRole, account: testMalloryAddr, expectedError: "unauthorized"},
		{name: "admin role is not grantable", caller: testAdminAddr, role: manager.AdminRole, account: testKeeperAddr, expectedError: errInvalidRole},
		{name: "public role is not grantable", caller: testAdminAddr, role: manager.PublicRole, account: testKeeperAddr, expectedError: errInvalidRole},
		{name: "unregistered role", caller: testAdminAddr, role: testUnregisteredRole, account: testKeeperAddr, expectedError: errInvalidRole},
		{name: "invalid address", caller: testAdminAddr, role: DCAKeeperRole, account: address(""), expectedError: errInvalidAddress},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()

			if tt.granted {
				accessState.GrantRole(tt.role, tt.account)
			}

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() { GrantRole(cross(cur), tt.role, tt.account) })
				return
			}

			uassert.Equal(t, tt.expected, GrantRole(cross(cur), tt.role, tt.account))
			uassert.True(t, HasRole(tt.role, tt.account))
			uassert.True(t, GetRoleMemberSince(tt.role, tt.account) > 0)
		})
	}
}

func TestRevokeRole(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		role          manager.RoleId
		granted       bool
		expected      bool
		expectedError string
	}{
		{name: "admin revokes a member", caller: testAdminAddr, role: DCAKeeperRole, granted: true, expected: true},
		{name: "not a member", caller: testAdminAddr, role: DCAKeeperRole, granted: false, expected: false},
		{name: "non-admin", caller: testMalloryAddr, role: DCAKeeperRole, granted: true, expectedError: "unauthorized"},
		{name: "unregistered role", caller: testAdminAddr, role: testUnregisteredRole, expectedError: errInvalidRole},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()

			if tt.granted {
				accessState.GrantRole(tt.role, testKeeperAddr)
			}

			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() { RevokeRole(cross(cur), tt.role, testKeeperAddr) })
				return
			}

			uassert.Equal(t, tt.expected, RevokeRole(cross(cur), tt.role, testKeeperAddr))
			uassert.False(t, HasRole(tt.role, testKeeperAddr))
		})
	}
}

func TestRenounceRole(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		role          manager.RoleId
		confirmation  address
		expected      bool
		expectedError string
	}{
		{name: "keeper renounces", role: DCAKeeperRole, confirmation: testKeeperAddr, expected: true},
		{name: "confirmation mismatch", role: DCAKeeperRole, confirmation: testMalloryAddr, expectedError: "bad confirmation"},
		{name: "unregistered role", role: testUnregisteredRole, confirmation: testKeeperAddr, expectedError: errInvalidRole},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			accessState.GrantRole(DCAKeeperRole, testKeeperAddr)
			testing.SetRealm(testing.NewUserRealm(testKeeperAddr))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() { RenounceRole(cross(cur), tt.role, tt.confirmation) })
				return
			}

			uassert.Equal(t, tt.expected, RenounceRole(cross(cur), tt.role, tt.confirmation))
			uassert.False(t, HasRole(tt.role, testKeeperAddr))
		})
	}
}

func TestSetRoleGrantDelay(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		role          manager.RoleId
		delay         uint32
		expectedError string
	}{
		{name: "admin schedules a delay", caller: testAdminAddr, role: DCAKeeperRole, delay: 3_600},
		{name: "non-admin", caller: testMalloryAddr, role: DCAKeeperRole, delay: 3_600, expectedError: "unauthorized"},
		{name: "unregistered role", caller: testAdminAddr, role: testUnregisteredRole, delay: 3_600, expectedError: errInvalidRole},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() { SetRoleGrantDelay(cross(cur), tt.role, tt.delay) })
				return
			}

			// The new delay waits the setback, so the current delay is unchanged.
			SetRoleGrantDelay(cross(cur), tt.role, tt.delay)
			uassert.Equal(t, uint32(0), GetRoleGrantDelay(tt.role))
		})
	}
}

func TestSetTargetFunctionRole(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		target        string
		role          manager.RoleId
		expectedError string
	}{
		{name: "restrict to a keeper role", caller: testAdminAddr, target: DCATarget, role: DCAKeeperRole},
		{name: "open to anyone", caller: testAdminAddr, target: testTarget, role: manager.PublicRole},
		{name: "non-admin", caller: testMalloryAddr, target: DCATarget, role: DCAKeeperRole, expectedError: "unauthorized"},
		{name: "admin role", caller: testAdminAddr, target: DCATarget, role: manager.AdminRole, expectedError: errInvalidRole},
		{name: "unregistered role", caller: testAdminAddr, target: DCATarget, role: testUnregisteredRole, expectedError: errInvalidRole},
		{name: "empty target", caller: testAdminAddr, target: "", role: DCAKeeperRole, expectedError: errInvalidTarget},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					SetTargetFunctionRole(cross(cur), tt.target, SelectorExecuteGroup, tt.role)
				})

				return
			}

			SetTargetFunctionRole(cross(cur), tt.target, SelectorExecuteGroup, tt.role)
			uassert.Equal(t, tt.role.Uint64(), GetTargetFunctionRole(tt.target, SelectorExecuteGroup).Uint64())
		})
	}
}

func TestSetTargetFunctionRoles(cur realm, t *testing.T) {
	selectors := []manager.Selector{SelectorExecuteGroup, "ClaimGroupOrders"}

	tests := []struct {
		name          string
		caller        address
		role          manager.RoleId
		expectedError string
	}{
		{name: "admin assigns selectors", caller: testAdminAddr, role: DCAKeeperRole},
		{name: "non-admin", caller: testMalloryAddr, role: DCAKeeperRole, expectedError: "unauthorized"},
		{name: "unregistered role", caller: testAdminAddr, role: testUnregisteredRole, expectedError: errInvalidRole},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					SetTargetFunctionRoles(cross(cur), DCATarget, selectors, tt.role)
				})

				return
			}

			SetTargetFunctionRoles(cross(cur), DCATarget, selectors, tt.role)

			for _, selector := range selectors {
				uassert.Equal(t, tt.role.Uint64(), GetTargetFunctionRole(DCATarget, selector).Uint64())
			}
		})
	}
}

func TestSetTargetClosed(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		target        string
		closed        bool
		expectedError string
	}{
		{name: "admin closes a target", caller: testAdminAddr, target: DCATarget, closed: true},
		{name: "admin reopens a target", caller: testAdminAddr, target: DCATarget, closed: false},
		{name: "non-admin", caller: testMalloryAddr, target: DCATarget, closed: true, expectedError: "unauthorized"},
		{name: "empty target", caller: testAdminAddr, target: "", closed: true, expectedError: errInvalidTarget},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					SetTargetClosed(cross(cur), tt.target, tt.closed)
				})

				return
			}

			SetTargetClosed(cross(cur), tt.target, tt.closed)
			uassert.Equal(t, tt.closed, IsTargetClosed(tt.target))
		})
	}
}

func TestIsAuthorized(t *testing.T) {
	tests := []struct {
		name     string
		setup    func()
		caller   address
		expected bool
	}{
		{name: "restricted to dca keepers by default", setup: func() {}, caller: testMalloryAddr, expected: false},
		{
			name:     "dca keeper by default",
			setup:    func() { accessState.GrantRole(DCAKeeperRole, testKeeperAddr) },
			caller:   testKeeperAddr,
			expected: true,
		},
		{
			name:     "public once reassigned",
			setup:    func() { accessState.SetTargetFunctionRole(DCATarget, SelectorExecuteGroup, manager.PublicRole) },
			caller:   testMalloryAddr,
			expected: true,
		},
		{
			name:     "restricted, not a member",
			setup:    func() { accessState.SetTargetFunctionRole(DCATarget, SelectorExecuteGroup, DCAKeeperRole) },
			caller:   testMalloryAddr,
			expected: false,
		},
		{
			name: "restricted, member",
			setup: func() {
				accessState.SetTargetFunctionRole(DCATarget, SelectorExecuteGroup, DCAKeeperRole)
				accessState.GrantRole(DCAKeeperRole, testKeeperAddr)
			},
			caller:   testKeeperAddr,
			expected: true,
		},
		{
			name: "member of another keeper role",
			setup: func() {
				accessState.SetTargetFunctionRole(DCATarget, SelectorExecuteGroup, DCAKeeperRole)
				accessState.GrantRole(LimitKeeperRole, testKeeperAddr)
			},
			caller:   testKeeperAddr,
			expected: false,
		},
		{name: "closed target", setup: func() { accessState.SetTargetClosed(DCATarget, true) }, caller: testMalloryAddr, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState()
			tt.setup()

			uassert.Equal(t, tt.expected, IsAuthorized(DCATarget, SelectorExecuteGroup, tt.caller))
		})
	}
}

func TestAssertIsAuthorizedCaller(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		role          manager.RoleId // assigned to the selector on this realm
		expectedPanic string
	}{
		{name: "public selector", role: manager.PublicRole},
		{name: "selector restricted to a role the caller lacks", role: DCAKeeperRole, expectedPanic: errUnauthorizedCall},
		{name: "unassigned selector", role: manager.AdminRole, expectedPanic: errUnauthorizedCall},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState()
			accessState.SetTargetFunctionRole(cur.PkgPath(), SelectorExecuteGroup, tt.role)

			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, func() { AssertIsAuthorizedCaller(0, cur, SelectorExecuteGroup) })
				return
			}

			uassert.NotPanics(t, cur, func() { AssertIsAuthorizedCaller(0, cur, SelectorExecuteGroup) })
		})
	}
}
