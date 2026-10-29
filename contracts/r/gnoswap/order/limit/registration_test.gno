package limit

import (
	"testing"

	plimit "gno.land/p/gnoswap/order/limit/v0"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

var registrationTestUser = testutils.TestAddress("limit-reg-user")

func TestRegisterInitializerRejectsUntrustedCallers(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		callerPath    string
		userCaller    bool
		expectedAbort string
	}{
		{
			name:          "package outside implementation namespace",
			callerPath:    "gno.land/r/gnoswap/other",
			expectedAbort: "version_manager: caller is not in the domain path",
		},
		{
			name:          "package colliding with namespace prefix",
			callerPath:    proxyPath + "x",
			expectedAbort: "version_manager: caller is not in the domain path",
		},
		{
			name:          "user caller",
			userCaller:    true,
			expectedAbort: "version_manager: caller cannot be user",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState()
			registerVersion(cur, implV0)

			if tt.userCaller {
				testing.SetRealm(testing.NewUserRealm(registrationTestUser))
			} else {
				testing.SetRealm(testing.NewCodeRealm(tt.callerPath))
			}

			uassert.AbortsContains(t, cur, tt.expectedAbort, func() {
				RegisterInitializer(cross(cur), func(_ int, rlm realm, _ plimit.ILimitOrderStore) plimit.ILimitOrder {
					return &stubLimitOrder{}
				})
			})

			uassert.Equal(t, implV0, GetImplementationPackagePath())
		})
	}
}

func TestRegisteredLimitInitializerChecksContextAndStore(cur realm, t *testing.T) {
	for _, tt := range []struct {
		name     string
		stale    bool
		store    any
		expected string
	}{
		{name: "stale realm", stale: true, expected: "rlm does not match the current crossing frame"},
		{name: "wrong store type", store: "not a store", expected: "domainStore is not an ILimitOrderStore"},
		{name: "nil store", expected: "domainStore is not an ILimitOrderStore"},
	} {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState()
			registerVersion(cur, implV0)
			initializer := versionManager.GetInitializers()[implV0]

			uassert.AbortsContains(t, cur, tt.expected, func() {
				if tt.stale {
					invokeStaleLimitInitializer(cross(cur), cur, initializer, NewLimitOrderStore(kvStore))
					return
				}

				invokeCurrentLimitInitializer(cross(cur), initializer, tt.store)
			})
			uassert.Equal(t, implV0, GetImplementationPackagePath())
		})
	}
}

func invokeStaleLimitInitializer(cur realm, stale realm, initializer func(_ int, rlm realm, value any) any, value any) any {
	return initializer(0, stale, value)
}

func invokeCurrentLimitInitializer(cur realm, initializer func(_ int, rlm realm, value any) any, value any) any {
	return initializer(0, cur, value)
}
