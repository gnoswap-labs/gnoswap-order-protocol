package manager

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestTargetConfigFunctionRole(t *testing.T) {
	tests := []struct {
		name     string
		config   *TargetConfig
		setup    func(c *TargetConfig)
		selector Selector
		expected RoleId
	}{
		{name: "unset selector defaults to admin", config: NewTargetConfig(false), setup: func(c *TargetConfig) {}, selector: "Execute", expected: AdminRole},
		{
			name:     "set selector",
			config:   NewTargetConfig(false),
			setup:    func(c *TargetConfig) { c.setFunctionRole("Execute", 3) },
			selector: "Execute",
			expected: 3,
		},
		{
			name:     "selectors set together",
			config:   NewTargetConfig(false),
			setup:    func(c *TargetConfig) { c.setFunctionRoles([]Selector{"Execute", "Settle"}, 4) },
			selector: "Settle",
			expected: 4,
		},
		{
			name:     "nil function roles map",
			config:   &TargetConfig{},
			setup:    func(c *TargetConfig) { c.setFunctionRole("Execute", 5) },
			selector: "Execute",
			expected: 5,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			tt.setup(tt.config)

			uassert.Equal(t, tt.expected.Uint64(), tt.config.functionRole(tt.selector).Uint64())
		})
	}
}

func TestTargetConfigClosed(t *testing.T) {
	tests := []struct {
		name     string
		initial  bool
		set      bool
		expected bool
	}{
		{name: "open", initial: false, set: false, expected: false},
		{name: "closed", initial: false, set: true, expected: true},
		{name: "reopened", initial: true, set: false, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := NewTargetConfig(tt.initial)
			config.setClosed(tt.set)

			uassert.Equal(t, tt.expected, config.isClosed())
		})
	}
}
