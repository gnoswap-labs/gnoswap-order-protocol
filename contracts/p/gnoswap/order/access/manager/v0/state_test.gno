package manager

import (
	"strings"
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"
)

const (
	testTarget              = "gno.land/r/gnoswap/order/dca"
	testRole       RoleId   = 1
	testOtherRole  RoleId   = 2
	testSelector   Selector = "ExecuteGroup"
	testOtherSel   Selector = "ClaimGroupOrders"
	testGrantDelay uint32   = 3_600
)

func TestStateHasRole(t *testing.T) {
	tests := []struct {
		name     string
		setup    func(s *State)
		role     RoleId
		expected bool
	}{
		{name: "public role", setup: func(s *State) {}, role: PublicRole, expected: true},
		{name: "unknown role", setup: func(s *State) {}, role: testRole, expected: false},
		{name: "granted role", setup: func(s *State) { s.GrantRole(testRole, testMember) }, role: testRole, expected: true},
		{name: "other role granted", setup: func(s *State) { s.GrantRole(testOtherRole, testMember) }, role: testRole, expected: false},
		{
			name: "grant delay pending",
			setup: func(s *State) {
				s.Roles[testRole] = NewRoleConfig(AdminRole, testGrantDelay)
				s.GrantRole(testRole, testMember)
			},
			role:     testRole,
			expected: false,
		},
		{
			name: "revoked role",
			setup: func(s *State) {
				s.GrantRole(testRole, testMember)
				s.RevokeRole(testRole, testMember)
			},
			role:     testRole,
			expected: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			tt.setup(&state)

			uassert.Equal(t, tt.expected, state.HasRole(tt.role, testMember).IsMember)
		})
	}
}

func TestStateGrantRole(t *testing.T) {
	tests := []struct {
		name          string
		setup         func(s *State)
		role          RoleId
		expected      bool
		expectedDelay int64 // since - now
		expectedPanic string
	}{
		{name: "new member", setup: func(s *State) {}, role: testRole, expected: true},
		{name: "existing member", setup: func(s *State) { s.GrantRole(testRole, testMember) }, role: testRole, expected: false},
		{
			name:          "grant delay shifts since",
			setup:         func(s *State) { s.Roles[testRole] = NewRoleConfig(AdminRole, testGrantDelay) },
			role:          testRole,
			expected:      true,
			expectedDelay: int64(testGrantDelay),
		},
		{name: "public role is locked", setup: func(s *State) {}, role: PublicRole, expectedPanic: "access manager locked role"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			tt.setup(&state)

			if tt.expectedPanic != "" {
				assertPanicContains(t, tt.expectedPanic, func() { state.GrantRole(tt.role, testMember) })
				return
			}

			uassert.Equal(t, tt.expected, state.GrantRole(tt.role, testMember))
			since := state.GetRoleMemberSince(tt.role, testMember)
			uassert.Equal(t, tt.expectedDelay, since.Int64()-CurrentTimePoint().Int64())
		})
	}
}

func TestStateRevokeRole(t *testing.T) {
	tests := []struct {
		name          string
		setup         func(s *State)
		role          RoleId
		expected      bool
		expectedPanic string
	}{
		{name: "member", setup: func(s *State) { s.GrantRole(testRole, testMember) }, role: testRole, expected: true},
		{name: "non-member", setup: func(s *State) {}, role: testRole, expected: false},
		{name: "public role is locked", setup: func(s *State) {}, role: PublicRole, expectedPanic: "access manager locked role"},
		{name: "last admin", setup: func(s *State) { s.GrantRole(AdminRole, testMember) }, role: AdminRole, expectedPanic: "access manager last admin"},
		{
			name: "admin with another admin",
			setup: func(s *State) {
				s.GrantRole(AdminRole, testMember)
				s.GrantRole(AdminRole, testOther)
			},
			role:     AdminRole,
			expected: true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			tt.setup(&state)

			if tt.expectedPanic != "" {
				assertPanicContains(t, tt.expectedPanic, func() { state.RevokeRole(tt.role, testMember) })
				return
			}

			uassert.Equal(t, tt.expected, state.RevokeRole(tt.role, testMember))
			uassert.False(t, state.HasRole(tt.role, testMember).IsMember)
		})
	}
}

func TestStateRenounceRole(t *testing.T) {
	tests := []struct {
		name          string
		confirmation  address
		expected      bool
		expectedPanic string
	}{
		{name: "confirmed by the account", confirmation: testMember, expected: true},
		{name: "confirmation mismatch", confirmation: testOther, expectedPanic: "access manager bad confirmation"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			state.GrantRole(testRole, testMember)

			if tt.expectedPanic != "" {
				assertPanicContains(t, tt.expectedPanic, func() { state.RenounceRole(testRole, testMember, tt.confirmation) })
				return
			}

			uassert.Equal(t, tt.expected, state.RenounceRole(testRole, testMember, tt.confirmation))
		})
	}
}

func TestStateSetRoleAdmin(t *testing.T) {
	tests := []struct {
		name          string
		role          RoleId
		admin         RoleId
		expectedPanic string
	}{
		{name: "custom admin", role: testRole, admin: testOtherRole},
		{name: "admin role is locked", role: AdminRole, admin: testOtherRole, expectedPanic: "access manager locked role"},
		{name: "public role is locked", role: PublicRole, admin: testOtherRole, expectedPanic: "access manager locked role"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			uassert.Equal(t, AdminRole.Uint64(), state.GetRoleAdmin(tt.role).Uint64())

			if tt.expectedPanic != "" {
				assertPanicContains(t, tt.expectedPanic, func() { state.SetRoleAdmin(tt.role, tt.admin) })
				return
			}

			state.SetRoleAdmin(tt.role, tt.admin)
			uassert.Equal(t, tt.admin.Uint64(), state.GetRoleAdmin(tt.role).Uint64())
		})
	}
}

func TestStateSetGrantDelay(t *testing.T) {
	tests := []struct {
		name           string
		role           RoleId
		newDelay       uint32
		expectedDelay  uint32
		expectedEffect int64 // effect - now
		expectedPanic  string
	}{
		{name: "change waits the min setback", role: testRole, newDelay: testGrantDelay, expectedDelay: 0, expectedEffect: int64(MinSetback)},
		{name: "admin role is allowed", role: AdminRole, newDelay: testGrantDelay, expectedDelay: 0, expectedEffect: int64(MinSetback)},
		{name: "public role is locked", role: PublicRole, newDelay: testGrantDelay, expectedPanic: "access manager locked role"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()

			if tt.expectedPanic != "" {
				assertPanicContains(t, tt.expectedPanic, func() { state.SetGrantDelay(tt.role, tt.newDelay) })
				return
			}

			state.SetGrantDelay(tt.role, tt.newDelay)
			uassert.Equal(t, tt.expectedDelay, state.GetRoleGrantDelay(tt.role))
			uassert.Equal(t, tt.expectedEffect, state.GetRoleGrantDelayEffect(tt.role).Int64()-CurrentTimePoint().Int64())
		})
	}
}

func TestStateTargetFunctionRole(t *testing.T) {
	tests := []struct {
		name     string
		setup    func(s *State)
		selector Selector
		expected RoleId
	}{
		{name: "unset defaults to admin", setup: func(s *State) {}, selector: testSelector, expected: AdminRole},
		{name: "set selector", setup: func(s *State) { s.SetTargetFunctionRole(testTarget, testSelector, testRole) }, selector: testSelector, expected: testRole},
		{
			name: "selectors set together",
			setup: func(s *State) {
				s.SetTargetFunctionRoles(testTarget, []Selector{testSelector, testOtherSel}, PublicRole)
			},
			selector: testOtherSel,
			expected: PublicRole,
		},
		{
			name:     "other selector unchanged",
			setup:    func(s *State) { s.SetTargetFunctionRole(testTarget, testSelector, testRole) },
			selector: testOtherSel,
			expected: AdminRole,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			tt.setup(&state)

			uassert.Equal(t, tt.expected.Uint64(), state.GetTargetFunctionRole(testTarget, tt.selector).Uint64())
		})
	}
}

func TestStateCanCall(t *testing.T) {
	tests := []struct {
		name     string
		setup    func(s *State)
		expected bool
	}{
		{name: "unset selector requires admin", setup: func(s *State) {}, expected: false},
		{
			name: "admin calls an unset selector",
			setup: func(s *State) {
				s.GrantRole(AdminRole, testMember)
			},
			expected: true,
		},
		{name: "public selector", setup: func(s *State) { s.SetTargetFunctionRole(testTarget, testSelector, PublicRole) }, expected: true},
		{
			name: "member of the selector role",
			setup: func(s *State) {
				s.SetTargetFunctionRole(testTarget, testSelector, testRole)
				s.GrantRole(testRole, testMember)
			},
			expected: true,
		},
		{name: "not a member", setup: func(s *State) { s.SetTargetFunctionRole(testTarget, testSelector, testRole) }, expected: false},
		{
			name: "closed target",
			setup: func(s *State) {
				s.SetTargetFunctionRole(testTarget, testSelector, PublicRole)
				s.SetTargetClosed(testTarget, true)
			},
			expected: false,
		},
		{
			name: "reopened target",
			setup: func(s *State) {
				s.SetTargetFunctionRole(testTarget, testSelector, PublicRole)
				s.SetTargetClosed(testTarget, true)
				s.SetTargetClosed(testTarget, false)
			},
			expected: true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			tt.setup(&state)

			uassert.Equal(t, tt.expected, state.CanCall(testMember, testTarget, testSelector).Immediate)
			uassert.Equal(t, tt.expected, state.IsAuthorized(testMember, testTarget, testSelector))
		})
	}
}

func TestStateCanAdminRole(t *testing.T) {
	tests := []struct {
		name     string
		setup    func(s *State)
		expected bool
	}{
		{name: "no admin", setup: func(s *State) {}, expected: false},
		{name: "admin role member", setup: func(s *State) { s.GrantRole(AdminRole, testMember) }, expected: true},
		{
			name: "member of the custom admin role",
			setup: func(s *State) {
				s.SetRoleAdmin(testRole, testOtherRole)
				s.GrantRole(testOtherRole, testMember)
			},
			expected: true,
		},
		{
			name: "admin role member when a custom admin is set",
			setup: func(s *State) {
				s.SetRoleAdmin(testRole, testOtherRole)
				s.GrantRole(AdminRole, testMember)
			},
			expected: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			tt.setup(&state)

			uassert.Equal(t, tt.expected, state.CanAdminRole(testRole, testMember).Immediate)
		})
	}
}

func TestStateCanManageTarget(t *testing.T) {
	tests := []struct {
		name     string
		setup    func(s *State)
		expected bool
	}{
		{name: "no admin", setup: func(s *State) {}, expected: false},
		{name: "admin role member", setup: func(s *State) { s.GrantRole(AdminRole, testMember) }, expected: true},
		{name: "other role member", setup: func(s *State) { s.GrantRole(testRole, testMember) }, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			state := NewState()
			tt.setup(&state)

			uassert.Equal(t, tt.expected, state.CanManageTarget(testMember).Immediate)
		})
	}
}

func TestRequireUnlockedConfigRole(t *testing.T) {
	tests := []struct {
		name          string
		role          RoleId
		expectedPanic bool
	}{
		{name: "custom role", role: testRole, expectedPanic: false},
		{name: "admin role", role: AdminRole, expectedPanic: true},
		{name: "public role", role: PublicRole, expectedPanic: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if tt.expectedPanic {
				assertPanicContains(t, "access manager locked role", func() { RequireUnlockedConfigRole(tt.role) })
				return
			}

			uassert.Equal(t, "", panicMessage(func() { RequireUnlockedConfigRole(tt.role) }))
		})
	}
}

// panicMessage runs fn and returns its panic value as a string,
// or "" if it does not panic.
func panicMessage(fn func()) (message string) {
	defer func() {
		if r := recover(); r != nil {
			message = ufmt.Sprintf("%v", r)
		}
	}()

	fn()

	return ""
}

func assertPanicContains(t *testing.T, substr string, fn func()) {
	t.Helper()

	message := panicMessage(fn)
	uassert.True(t, strings.Contains(message, substr), "panic "+message+" does not contain "+substr)
}
