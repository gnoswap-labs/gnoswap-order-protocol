package dca

import (
	"chain/runtime"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	prbac "gno.land/p/gnoswap/rbac/v1"
	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"

	"gno.land/r/gnoswap/access/v1"
)

var (
	testAdminAddr, _      = access.GetAddress(prbac.ROLE_ADMIN.String())
	testGovernanceAddr, _ = access.GetAddress(prbac.ROLE_GOVERNANCE.String())
	testUserAddr          = testutils.TestAddress("user")
)

func TestRegisterInitializer(cur realm, t *testing.T) {
	tests := []struct {
		name            string
		setup           func(cur realm)
		callerRealm     runtime.Realm
		initializer     func(_ int, rlm realm, s pdca.IDCAOrderStore) pdca.IDCAOrder
		expectedVersion string
		expectedPath    string
		expectedAbort   string
		expectNoVersion bool // the abort happens before registering
	}{
		{
			name:            "first registration becomes active",
			callerRealm:     testing.NewCodeRealm(testDomainPath + "/impl/v0"),
			initializer:     makeMockInitializer("v0"),
			expectedVersion: "v0",
			expectedPath:    testDomainPath + "/impl/v0",
		},
		{
			name:            "later registration keeps the active version",
			setup:           func(cur realm) { registerMock(cur, "v0") },
			callerRealm:     testing.NewCodeRealm(testDomainPath + "/v1"),
			initializer:     makeMockInitializer("v1"),
			expectedVersion: "v0",
			expectedPath:    testDomainPath + "/v0",
		},
		{
			name:          "duplicate registration",
			setup:         func(cur realm) { registerMock(cur, "v0") },
			callerRealm:   testing.NewCodeRealm(testDomainPath + "/v0"),
			initializer:   makeMockInitializer("v0"),
			expectedAbort: "version_manager: initializer already registered",
		},
		{
			name:          "package outside the domain path",
			callerRealm:   testing.NewCodeRealm("gno.land/r/gnoswap/other"),
			initializer:   makeMockInitializer("v0"),
			expectedAbort: "version_manager: caller is not in the domain path",
		},
		{
			name:          "path sharing the domain prefix without a slash",
			callerRealm:   testing.NewCodeRealm(testDomainPath + "x"),
			initializer:   makeMockInitializer("v0"),
			expectedAbort: "version_manager: caller is not in the domain path",
		},
		{
			name:          "user caller",
			callerRealm:   testing.NewUserRealm(testUserAddr),
			initializer:   makeMockInitializer("v0"),
			expectedAbort: "version_manager: caller cannot be user",
		},
		{
			name:        "initializer returning no implementation",
			callerRealm: testing.NewCodeRealm(testDomainPath + "/v0"),
			initializer: func(_ int, rlm realm, s pdca.IDCAOrderStore) pdca.IDCAOrder {
				return nil
			},
			expectedAbort: "implementation is not initialized",
		},
		{
			name:            "nil initializer",
			callerRealm:     testing.NewCodeRealm(testDomainPath + "/v0"),
			initializer:     nil,
			expectedAbort:   ErrNilInitializer,
			expectNoVersion: true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)

			if tt.setup != nil {
				tt.setup(cur)
			}

			testing.SetRealm(tt.callerRealm)

			if tt.expectedAbort != "" {
				uassert.AbortsContains(t, cur, tt.expectedAbort, func() {
					RegisterInitializer(cross(cur), tt.initializer)
				})

				if tt.expectNoVersion {
					uassert.Equal(t, "", GetImplementationPackagePath())
				}

				return
			}

			RegisterInitializer(cross(cur), tt.initializer)
			uassert.Equal(t, tt.expectedVersion, mockImplementation().version)
			uassert.Equal(t, tt.expectedPath, GetImplementationPackagePath())
		})
	}
}

func TestRegisterInitializerPassesTheDomainStore(cur realm, t *testing.T) {
	resetTestState(cur, t)
	registerMock(cur, "v0")

	s := mockImplementation().store
	uassert.NotNil(t, s)
	uassert.False(t, s.HasOrders()) // a fresh store wrapping kvStore
}

func TestRegisteredInitializerChecks(cur realm, t *testing.T) {
	tests := []struct {
		name          string
		staleRealm    bool
		domainStore   func() any
		expectedAbort string
	}{
		{
			name:          "spoofed realm",
			staleRealm:    true,
			domainStore:   func() any { return NewDCAOrderStore(kvStore) },
			expectedAbort: "rlm does not match the current crossing frame",
		},
		{
			name:          "domain store of another type",
			domainStore:   func() any { return "store" },
			expectedAbort: "domainStore is not an IDCAOrderStore",
		},
		{
			name:          "nil domain store",
			domainStore:   func() any { return nil },
			expectedAbort: "domainStore is not an IDCAOrderStore",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)
			registerMock(cur, "v0")

			initializer := versionManager.GetInitializers()[testDomainPath+"/v0"]
			urequire.NotNil(t, initializer)

			uassert.AbortsContains(t, cur, tt.expectedAbort, func() {
				if tt.staleRealm {
					invokeInitializer(cross(cur), cur, initializer, tt.domainStore())
					return
				}

				invokeCurrentInitializer(cross(cur), initializer, tt.domainStore())
			})
		})
	}
}

// invokeCurrentInitializer calls initializer with the current realm.
func invokeCurrentInitializer(cur realm, initializer func(_ int, rlm realm, s any) any, s any) any {
	return initializer(0, cur, s)
}

func TestUpgradeImpl(cur realm, t *testing.T) {
	tests := []struct {
		name            string
		setup           func(cur realm)
		callerRealm     runtime.Realm
		packagePath     string
		expectedVersion string
		expectedAbort   string
	}{
		{
			name: "admin switches to a registered version",
			setup: func(cur realm) {
				registerMock(cur, "v0")
				registerMock(cur, "v1")
			},
			callerRealm:     testing.NewUserRealm(testAdminAddr),
			packagePath:     testDomainPath + "/v1",
			expectedVersion: "v1",
		},
		{
			name: "governance switches to a registered version",
			setup: func(cur realm) {
				registerMock(cur, "v0")
				registerMock(cur, "v1")
			},
			callerRealm:     testing.NewUserRealm(testGovernanceAddr),
			packagePath:     testDomainPath + "/v1",
			expectedVersion: "v1",
		},
		{
			name: "switching back to the active version reinitializes it",
			setup: func(cur realm) {
				registerMock(cur, "v0")
			},
			callerRealm:     testing.NewUserRealm(testAdminAddr),
			packagePath:     testDomainPath + "/v0",
			expectedVersion: "v0",
		},
		{
			name: "non-admin caller",
			setup: func(cur realm) {
				registerMock(cur, "v0")
				registerMock(cur, "v1")
			},
			callerRealm:     testing.NewUserRealm(testUserAddr),
			packagePath:     testDomainPath + "/v1",
			expectedVersion: "v0",
			expectedAbort:   "unauthorized",
		},
		{
			name:            "unregistered version",
			setup:           func(cur realm) { registerMock(cur, "v0") },
			callerRealm:     testing.NewUserRealm(testAdminAddr),
			packagePath:     testDomainPath + "/v9",
			expectedVersion: "v0",
			expectedAbort:   "version_manager: initializer not found for package path:" + testDomainPath + "/v9",
		},
		{
			name:            "empty package path",
			setup:           func(cur realm) { registerMock(cur, "v0") },
			callerRealm:     testing.NewUserRealm(testAdminAddr),
			packagePath:     "",
			expectedVersion: "v0",
			expectedAbort:   "version_manager: initializer not found",
		},
		{
			name: "blocked while a group execution is in progress",
			setup: func(cur realm) {
				registerMock(cur, "v0")
				registerMock(cur, "v1")
				testing.SetRealm(testing.NewCodeRealm(testDomainPath))
				urequire.NoError(t, NewDCAOrderStore(kvStore).SetExecuting(0, cur, true))
			},
			callerRealm:     testing.NewUserRealm(testAdminAddr),
			packagePath:     testDomainPath + "/v1",
			expectedVersion: "v0",
			expectedAbort:   ErrUpgradeWhileExecuting,
		},
		{
			name: "allowed once the execution flag is cleared",
			setup: func(cur realm) {
				registerMock(cur, "v0")
				registerMock(cur, "v1")
				testing.SetRealm(testing.NewCodeRealm(testDomainPath))

				s := NewDCAOrderStore(kvStore)
				urequire.NoError(t, s.SetExecuting(0, cur, true))
				urequire.NoError(t, s.SetExecuting(0, cur, false))
			},
			callerRealm:     testing.NewUserRealm(testAdminAddr),
			packagePath:     testDomainPath + "/v1",
			expectedVersion: "v1",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)
			tt.setup(cur)

			testing.SetRealm(tt.callerRealm)

			if tt.expectedAbort != "" {
				uassert.AbortsContains(t, cur, tt.expectedAbort, func() {
					UpgradeImpl(cross(cur), tt.packagePath)
				})
			} else {
				UpgradeImpl(cross(cur), tt.packagePath)
				uassert.Equal(t, tt.packagePath, GetImplementationPackagePath())
			}

			uassert.Equal(t, tt.expectedVersion, mockImplementation().version)
		})
	}
}

func TestUpgradeImplRejectsAVersionThatIsNotAnImplementation(cur realm, t *testing.T) {
	resetTestState(cur, t)
	registerMock(cur, "v0")

	testing.SetRealm(testing.NewCodeRealm(testDomainPath + "/raw"))
	urequire.NoError(t, registerRawInitializer(cross(cur), func(_ int, rlm realm, s any) any { return "not an implementation" }))

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	uassert.AbortsContains(t, cur, "impl is not an IDCAOrder", func() {
		UpgradeImpl(cross(cur), testDomainPath+"/raw")
	})
}

func TestGetImplementationPackagePath(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		setup    func(cur realm)
		expected string
	}{
		{name: "nothing registered", setup: func(cur realm) {}, expected: ""},
		{name: "first registration", setup: func(cur realm) { registerMock(cur, "v0") }, expected: testDomainPath + "/v0"},
		{
			name: "after an upgrade",
			setup: func(cur realm) {
				registerMock(cur, "v0")
				registerMock(cur, "v1")
				testing.SetRealm(testing.NewUserRealm(testAdminAddr))
				UpgradeImpl(cross(cur), testDomainPath+"/v1")
			},
			expected: testDomainPath + "/v1",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)
			tt.setup(cur)

			uassert.Equal(t, tt.expected, GetImplementationPackagePath())
		})
	}
}
