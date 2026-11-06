package halt

import (
	"strings"
	"testing"

	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
	_ "gno.land/r/gnoswap/rbac/v1" // registers the admin role
)

var (
	testAdminAddr   = access.MustGetAddress(prbac.ROLE_ADMIN.String())
	testMalloryAddr = testutils.TestAddress("mallory")
)

// haltSwitch is a switch turned on before a test case runs.
type haltSwitch struct {
	target    string
	operation string
}

// resetState restores the deployment targets and turns on switches.
func resetState(switches []haltSwitch) {
	targets = []string{TargetDCA, TargetLimit}

	halted = map[string]bool{}
	for _, s := range switches {
		halted[switchKey(s.target, s.operation)] = true
	}
}

func TestDefaultTargets(t *testing.T) {
	tests := []struct {
		name     string
		target   string
		expected bool
	}{
		{name: "dca", target: TargetDCA, expected: true},
		{name: "limit", target: TargetLimit, expected: true},
		{name: "all is not a target", target: TargetAll, expected: false},
		{name: "unregistered", target: "keeper", expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState(nil)

			uassert.Equal(t, tt.expected, contains(GetTargets(), tt.target))
		})
	}
}

func TestGetOperations(t *testing.T) {
	got := GetOperations()
	uassert.Equal(t, OperationExecute+","+OperationWithdraw, strings.Join(got, ","))

	// The result is a copy.
	got[0] = "mutated"

	uassert.Equal(t, OperationExecute, GetOperations()[0])
}

func TestAddTarget(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		target        string
		expectedError string
	}{
		{name: "admin adds a target", caller: testAdminAddr, target: "keeper"},
		{name: "digits, underscore, and dash", caller: testAdminAddr, target: "twap_v2-beta"},
		{name: "max length", caller: testAdminAddr, target: strings.Repeat("a", maxTargetLength)},
		{name: "non-admin", caller: testMalloryAddr, target: "keeper", expectedError: "unauthorized"},
		{name: "already registered", caller: testAdminAddr, target: TargetDCA, expectedError: errTargetExists},
		{name: "reserved all", caller: testAdminAddr, target: TargetAll, expectedError: errInvalidTarget},
		{name: "empty", caller: testAdminAddr, target: "", expectedError: errInvalidTarget},
		{name: "too long", caller: testAdminAddr, target: strings.Repeat("a", maxTargetLength+1), expectedError: errInvalidTarget},
		{name: "uppercase", caller: testAdminAddr, target: "Keeper", expectedError: errInvalidTarget},
		{name: "separator", caller: testAdminAddr, target: "dca:v2", expectedError: errInvalidTarget},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(nil)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					AddTarget(cross(cur), tt.target)
				})

				return
			}

			AddTarget(cross(cur), tt.target)
			uassert.True(t, contains(GetTargets(), tt.target))
			uassert.Equal(t, 3, len(GetTargets()))

			// A new target starts with every operation running.
			for _, operation := range operations {
				uassert.False(t, IsHalted(tt.target, operation))
			}
		})
	}
}

func TestSetHalted(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		target        string
		operation     string
		halted        bool
		expectedError string
	}{
		{name: "admin halts every target", caller: testAdminAddr, target: TargetAll, operation: OperationExecute, halted: true},
		{name: "admin halts dca execution", caller: testAdminAddr, target: TargetDCA, operation: OperationExecute, halted: true},
		{name: "admin halts limit withdrawals", caller: testAdminAddr, target: TargetLimit, operation: OperationWithdraw, halted: true},
		{name: "admin resumes", caller: testAdminAddr, target: TargetDCA, operation: OperationWithdraw, halted: false},
		{name: "non-admin", caller: testMalloryAddr, target: TargetAll, operation: OperationExecute, halted: true, expectedError: "unauthorized"},
		{name: "unregistered target", caller: testAdminAddr, target: "keeper", operation: OperationExecute, halted: true, expectedError: errInvalidTarget},
		{name: "unknown operation", caller: testAdminAddr, target: TargetDCA, operation: "order", halted: true, expectedError: errInvalidOperation},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(nil)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					SetHalted(cross(cur), tt.target, tt.operation, tt.halted)
				})

				return
			}

			SetHalted(cross(cur), tt.target, tt.operation, tt.halted)
			uassert.Equal(t, tt.halted, IsHalted(tt.target, tt.operation))
		})
	}
}

func TestSetHaltedOnAddedTarget(cur realm, t *testing.T) {
	tests := []struct {
		name      string
		operation string
	}{
		{name: "execute", operation: OperationExecute},
		{name: "withdraw", operation: OperationWithdraw},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(nil)
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))

			AddTarget(cross(cur), "keeper")
			SetHalted(cross(cur), "keeper", tt.operation, true)

			uassert.True(t, IsHalted("keeper", tt.operation))
			uassert.False(t, IsHalted(TargetDCA, tt.operation))
		})
	}
}

func TestIsHalted(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		switches      []haltSwitch
		target        string
		operation     string
		expected      bool
		expectedPanic string
	}{
		{name: "nothing halted", target: TargetDCA, operation: OperationExecute, expected: false},
		{
			name:      "own switch",
			switches:  []haltSwitch{{TargetDCA, OperationExecute}},
			target:    TargetDCA,
			operation: OperationExecute,
			expected:  true,
		},
		{
			name:      "every-target switch",
			switches:  []haltSwitch{{TargetAll, OperationWithdraw}},
			target:    TargetLimit,
			operation: OperationWithdraw,
			expected:  true,
		},
		{
			name:      "another target's switch",
			switches:  []haltSwitch{{TargetLimit, OperationExecute}},
			target:    TargetDCA,
			operation: OperationExecute,
			expected:  false,
		},
		{
			name:      "target switch does not halt every target",
			switches:  []haltSwitch{{TargetDCA, OperationExecute}},
			target:    TargetAll,
			operation: OperationExecute,
			expected:  false,
		},
		{
			name:      "other operation halted",
			switches:  []haltSwitch{{TargetDCA, OperationWithdraw}},
			target:    TargetDCA,
			operation: OperationExecute,
			expected:  false,
		},
		{name: "unregistered target", target: "keeper", operation: OperationExecute, expectedPanic: errInvalidTarget},
		{name: "unknown operation", target: TargetDCA, operation: "order", expectedPanic: errInvalidOperation},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(tt.switches)

			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, func() {
					IsHalted(tt.target, tt.operation)
				})

				return
			}

			uassert.Equal(t, tt.expected, IsHalted(tt.target, tt.operation))
		})
	}
}

func TestGetHaltedJSON(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		switches      []haltSwitch
		target        string
		expected      string
		expectedPanic string
	}{
		{name: "nothing halted", target: TargetDCA, expected: `{"execute":false,"withdraw":false}`},
		{
			name:     "own and every-target switches",
			switches: []haltSwitch{{TargetLimit, OperationExecute}, {TargetAll, OperationWithdraw}},
			target:   TargetLimit,
			expected: `{"execute":true,"withdraw":true}`,
		},
		{name: "unregistered target", target: "keeper", expectedPanic: errInvalidTarget},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(tt.switches)

			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, func() {
					GetHaltedJSON(tt.target)
				})

				return
			}

			uassert.Equal(t, tt.expected, GetHaltedJSON(tt.target))
		})
	}
}
