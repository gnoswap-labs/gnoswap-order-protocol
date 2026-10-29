package halt

import (
	"strings"
	"testing"

	prbac "gno.land/p/gnoswap/rbac/v1"
	uassert "gno.land/p/nt/uassert/v0"

	"gno.land/r/gnoswap/access/v1"
)

var testGovernanceAddr, _ = access.GetAddress(prbac.ROLE_GOVERNANCE.String())

func TestValidateTargetName(t *testing.T) {
	tests := []struct {
		name          string
		target        string
		expectedError string
	}{
		{name: "single letter", target: "a"},
		{name: "single digit", target: "7"},
		{name: "single underscore", target: "_"},
		{name: "single dash", target: "-"},
		{name: "every allowed class", target: "az09_-"},
		{name: "exactly the max length", target: strings.Repeat("z", maxTargetLength)},
		{name: "empty", target: "", expectedError: errInvalidTarget},
		{name: "one past the max length", target: strings.Repeat("z", maxTargetLength+1), expectedError: errInvalidTarget},
		{name: "reserved all", target: TargetAll, expectedError: errInvalidTarget},
		{name: "all in another case is a bad character", target: "ALL", expectedError: "invalid character"},
		{name: "uppercase letter", target: "dcA", expectedError: "invalid character"},
		{name: "space", target: "my target", expectedError: "invalid character"},
		{name: "leading space", target: " dca", expectedError: "invalid character"},
		{name: "dot", target: "dca.v2", expectedError: "invalid character"},
		{name: "colon, the switch key separator", target: "dca:execute", expectedError: "invalid character"},
		{name: "slash", target: "order/dca", expectedError: "invalid character"},
		{name: "non-ASCII letter", target: "dcä", expectedError: "invalid character"},
		{name: "character just below a", target: "`", expectedError: "invalid character"},
		{name: "character just above z", target: "{", expectedError: "invalid character"},
		{name: "character just below 0", target: "/", expectedError: "invalid character"},
		{name: "character just above 9", target: ":", expectedError: "invalid character"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := validateTargetName(tt.target)
			if tt.expectedError == "" {
				uassert.NoError(t, err)
				return
			}

			uassert.ErrorContains(t, err, errInvalidTarget)
			uassert.ErrorContains(t, err, tt.expectedError)
		})
	}
}

func TestValidate(t *testing.T) {
	tests := []struct {
		name          string
		target        string
		operation     string
		expectedError string
	}{
		{name: "dca execute", target: TargetDCA, operation: OperationExecute},
		{name: "limit withdraw", target: TargetLimit, operation: OperationWithdraw},
		{name: "all is a valid switch target", target: TargetAll, operation: OperationExecute},
		{name: "unregistered target", target: "keeper", operation: OperationExecute, expectedError: errInvalidTarget},
		{name: "empty target", target: "", operation: OperationExecute, expectedError: errInvalidTarget},
		{name: "target checked before operation", target: "keeper", operation: "order", expectedError: errInvalidTarget},
		{name: "unknown operation", target: TargetDCA, operation: "order", expectedError: errInvalidOperation},
		{name: "empty operation", target: TargetDCA, operation: "", expectedError: errInvalidOperation},
		{name: "operation in another case", target: TargetDCA, operation: "Execute", expectedError: errInvalidOperation},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState(nil)

			err := validate(tt.target, tt.operation)
			if tt.expectedError == "" {
				uassert.NoError(t, err)
				return
			}

			uassert.ErrorContains(t, err, tt.expectedError)
		})
	}
}

func TestSwitchKeyAndContains(t *testing.T) {
	tests := []struct {
		name     string
		actual   any
		expected any
	}{
		{name: "switch key", actual: switchKey(TargetDCA, OperationExecute), expected: "dca:execute"},
		{name: "all switch key", actual: switchKey(TargetAll, OperationWithdraw), expected: "all:withdraw"},
		{name: "contains a value", actual: contains([]string{"a", "b"}, "b"), expected: true},
		{name: "does not contain a value", actual: contains([]string{"a", "b"}, "c"), expected: false},
		{name: "empty list", actual: contains(nil, "a"), expected: false},
		{name: "empty value is not matched by default", actual: contains([]string{"a"}, ""), expected: false},
		{name: "isTarget for a default target", actual: isTarget(TargetLimit), expected: true},
		{name: "isTarget for all", actual: isTarget(TargetAll), expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState(nil)

			uassert.Equal(t, tt.expected, tt.actual)
		})
	}
}

func TestAddTargetCallers(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		expectedError string
	}{
		{name: "admin", caller: testAdminAddr},
		{name: "governance", caller: testGovernanceAddr},
		{name: "user", caller: testMalloryAddr, expectedError: "unauthorized"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(nil)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					AddTarget(cross(cur), "twap")
				})
				uassert.False(t, isTarget("twap"))

				return
			}

			AddTarget(cross(cur), "twap")
			uassert.True(t, isTarget("twap"))
		})
	}
}

func TestAddTargetRejectsBeforeRegistering(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		target        string
		expectedError string
	}{
		{name: "duplicate default", target: TargetLimit, expectedError: errTargetExists},
		{name: "invalid name", target: "Twap", expectedError: errInvalidTarget},
		{name: "reserved all", target: TargetAll, expectedError: errInvalidTarget},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(nil)
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))

			uassert.AbortsContains(t, cur, tt.expectedError, func() {
				AddTarget(cross(cur), tt.target)
			})
			uassert.Equal(t, 2, len(GetTargets()))
		})
	}
}

func TestAddTargetTwice(cur realm, t *testing.T) {
	resetState(nil)
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))

	AddTarget(cross(cur), "twap")
	uassert.AbortsContains(t, cur, errTargetExists, func() {
		AddTarget(cross(cur), "twap")
	})
	uassert.Equal(t, 3, len(GetTargets()))
}

func TestGetTargets(cur realm, t *testing.T) {
	resetState(nil)
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))

	AddTarget(cross(cur), "zeta")
	AddTarget(cross(cur), "alpha")

	// Registration order, not sorted.
	uassert.Equal(t, "dca,limit,zeta,alpha", strings.Join(GetTargets(), ","))

	// The returned slice is a copy.
	got := GetTargets()
	got[0] = "mutated"

	uassert.Equal(t, TargetDCA, GetTargets()[0])
	uassert.True(t, isTarget(TargetDCA))
	uassert.False(t, isTarget("mutated"))
}

func TestSetHaltedCallers(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		caller        address
		expectedError string
	}{
		{name: "admin", caller: testAdminAddr},
		{name: "governance", caller: testGovernanceAddr},
		{name: "user", caller: testMalloryAddr, expectedError: "unauthorized"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(nil)
			testing.SetRealm(testing.NewUserRealm(tt.caller))

			if tt.expectedError != "" {
				uassert.AbortsContains(t, cur, tt.expectedError, func() {
					SetHalted(cross(cur), TargetDCA, OperationExecute, true)
				})
				uassert.False(t, IsHalted(TargetDCA, OperationExecute))

				return
			}

			SetHalted(cross(cur), TargetDCA, OperationExecute, true)
			uassert.True(t, IsHalted(TargetDCA, OperationExecute))
		})
	}
}

func TestSetHaltedTransitions(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		switches []haltSwitch // on before the call
		target   string
		halt     bool
		expected bool
		stored   bool // the switch is kept in halted
	}{
		{name: "off to on", target: TargetDCA, halt: true, expected: true, stored: true},
		{name: "on to on is idempotent", switches: []haltSwitch{{TargetDCA, OperationWithdraw}}, target: TargetDCA, halt: true, expected: true, stored: true},
		{name: "on to off removes the switch", switches: []haltSwitch{{TargetDCA, OperationWithdraw}}, target: TargetDCA, halt: false, expected: false, stored: false},
		{name: "off to off is idempotent", target: TargetDCA, halt: false, expected: false, stored: false},
		{name: "all on", target: TargetAll, halt: true, expected: true, stored: true},
		{name: "all off", switches: []haltSwitch{{TargetAll, OperationWithdraw}}, target: TargetAll, halt: false, expected: false, stored: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(tt.switches)
			testing.SetRealm(testing.NewUserRealm(testAdminAddr))

			SetHalted(cross(cur), tt.target, OperationWithdraw, tt.halt)

			uassert.Equal(t, tt.expected, IsHalted(tt.target, OperationWithdraw))
			_, ok := halted[switchKey(tt.target, OperationWithdraw)]
			uassert.Equal(t, tt.stored, ok)
			// Other operations are untouched.
			uassert.False(t, IsHalted(tt.target, OperationExecute))
		})
	}
}

func TestSetHaltedAllCombinesWithTargets(cur realm, t *testing.T) {
	resetState(nil)
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))

	steps := []struct {
		name          string
		target        string
		halt          bool
		expectedDCA   bool
		expectedLimit bool
	}{
		{name: "dca on", target: TargetDCA, halt: true, expectedDCA: true, expectedLimit: false},
		{name: "all on", target: TargetAll, halt: true, expectedDCA: true, expectedLimit: true},
		{name: "dca off keeps the all switch", target: TargetDCA, halt: false, expectedDCA: true, expectedLimit: true},
		{name: "all off", target: TargetAll, halt: false, expectedDCA: false, expectedLimit: false},
	}

	for _, step := range steps {
		SetHalted(cross(cur), step.target, OperationExecute, step.halt)

		uassert.Equal(t, step.expectedDCA, IsHalted(TargetDCA, OperationExecute), step.name)
		uassert.Equal(t, step.expectedLimit, IsHalted(TargetLimit, OperationExecute), step.name)
	}
}

func TestIsHaltedCombinations(t *testing.T) {
	tests := []struct {
		name     string
		switches []haltSwitch
		target   string
		expected bool
	}{
		{name: "neither", target: TargetDCA, expected: false},
		{name: "own only", switches: []haltSwitch{{TargetDCA, OperationExecute}}, target: TargetDCA, expected: true},
		{name: "all only", switches: []haltSwitch{{TargetAll, OperationExecute}}, target: TargetDCA, expected: true},
		{name: "both", switches: []haltSwitch{{TargetDCA, OperationExecute}, {TargetAll, OperationExecute}}, target: TargetDCA, expected: true},
		{name: "all switch read for all", switches: []haltSwitch{{TargetAll, OperationExecute}}, target: TargetAll, expected: true},
		{name: "all with another operation", switches: []haltSwitch{{TargetAll, OperationWithdraw}}, target: TargetDCA, expected: false},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			resetState(tt.switches)

			uassert.Equal(t, tt.expected, IsHalted(tt.target, OperationExecute))
		})
	}
}

func TestGetHaltedJSONCombinations(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		switches []haltSwitch
		target   string
		expected string
	}{
		{name: "limit nothing halted", target: TargetLimit, expected: `{"execute":false,"withdraw":false}`},
		{name: "dca execute only", switches: []haltSwitch{{TargetDCA, OperationExecute}}, target: TargetDCA, expected: `{"execute":true,"withdraw":false}`},
		{name: "dca withdraw only", switches: []haltSwitch{{TargetDCA, OperationWithdraw}}, target: TargetDCA, expected: `{"execute":false,"withdraw":true}`},
		{name: "another target's switch", switches: []haltSwitch{{TargetLimit, OperationExecute}}, target: TargetDCA, expected: `{"execute":false,"withdraw":false}`},
		{name: "all reports its own switches", switches: []haltSwitch{{TargetAll, OperationExecute}}, target: TargetAll, expected: `{"execute":true,"withdraw":false}`},
		{name: "all ignores target switches", switches: []haltSwitch{{TargetDCA, OperationWithdraw}}, target: TargetAll, expected: `{"execute":false,"withdraw":false}`},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetState(tt.switches)

			uassert.Equal(t, tt.expected, GetHaltedJSON(tt.target))
		})
	}
}

func TestGetHaltedJSONOnAddedTarget(cur realm, t *testing.T) {
	resetState([]haltSwitch{{TargetAll, OperationWithdraw}})
	testing.SetRealm(testing.NewUserRealm(testAdminAddr))

	AddTarget(cross(cur), "twap")

	// A new target follows the all switches at once.
	uassert.Equal(t, `{"execute":false,"withdraw":true}`, GetHaltedJSON("twap"))
	uassert.PanicsContains(t, cur, errInvalidTarget, func() { GetHaltedJSON("") })
}
