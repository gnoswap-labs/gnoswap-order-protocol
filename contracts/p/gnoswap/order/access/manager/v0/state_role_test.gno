package manager

import (
	"testing"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

var (
	testMember = testutils.TestAddress("member")
	testOther  = testutils.TestAddress("other")
)

func TestRoleIdConversions(t *testing.T) {
	tests := []struct {
		name           string
		role           RoleId
		expectedUint64 uint64
		expectedString string
	}{
		{name: "admin role", role: AdminRole, expectedUint64: 0, expectedString: "0"},
		{name: "custom role", role: NewRoleId(7), expectedUint64: 7, expectedString: "7"},
		{name: "public role", role: PublicRole, expectedUint64: 18446744073709551615, expectedString: "18446744073709551615"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expectedUint64, tt.role.Uint64())
			uassert.Equal(t, tt.expectedString, tt.role.String())
		})
	}
}

func TestRoleConfigMembership(t *testing.T) {
	tests := []struct {
		name             string
		grantDelay       uint32
		setup            func(c *RoleConfig)
		at               TimePoint
		expectedIsMember bool
	}{
		{name: "missing member", setup: func(c *RoleConfig) {}, at: 100, expectedIsMember: false},
		{name: "granted member", setup: func(c *RoleConfig) { c.grant(testMember, 100) }, at: 100, expectedIsMember: true},
		{name: "pending grant delay", grantDelay: 5, setup: func(c *RoleConfig) { c.grant(testMember, 100) }, at: 104, expectedIsMember: false},
		{name: "after grant delay", grantDelay: 5, setup: func(c *RoleConfig) { c.grant(testMember, 100) }, at: 105, expectedIsMember: true},
		{
			name: "revoked member",
			setup: func(c *RoleConfig) {
				c.grant(testMember, 100)
				c.revoke(testMember)
			},
			at:               200,
			expectedIsMember: false,
		},
		{name: "other member granted", setup: func(c *RoleConfig) { c.grant(testOther, 100) }, at: 100, expectedIsMember: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			roleConfig := NewRoleConfig(AdminRole, tt.grantDelay)
			tt.setup(roleConfig)

			uassert.Equal(t, tt.expectedIsMember, roleConfig.hasMember(testMember, tt.at))
		})
	}
}

func TestRoleConfigGrantAndRevokeResults(t *testing.T) {
	tests := []struct {
		name     string
		setup    func(c *RoleConfig)
		action   func(c *RoleConfig) bool
		expected bool
	}{
		{name: "first grant is new", setup: func(c *RoleConfig) {}, action: func(c *RoleConfig) bool { return c.grant(testMember, 1) }, expected: true},
		{
			name:     "second grant is not new",
			setup:    func(c *RoleConfig) { c.grant(testMember, 1) },
			action:   func(c *RoleConfig) bool { return c.grant(testMember, 2) },
			expected: false,
		},
		{
			name:     "revoke of a member",
			setup:    func(c *RoleConfig) { c.grant(testMember, 1) },
			action:   func(c *RoleConfig) bool { return c.revoke(testMember) },
			expected: true,
		},
		{name: "revoke of a non-member", setup: func(c *RoleConfig) {}, action: func(c *RoleConfig) bool { return c.revoke(testMember) }, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			roleConfig := NewRoleConfig(AdminRole, 0)
			tt.setup(roleConfig)

			uassert.Equal(t, tt.expected, tt.action(roleConfig))
		})
	}
}
