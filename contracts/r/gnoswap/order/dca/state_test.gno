package dca

import (
	"chain"
	"testing"

	pdca "gno.land/p/gnoswap/order/dca/v0"
	"gno.land/p/gnoswap/store/v1"
	uassert "gno.land/p/nt/uassert/v0"
	urequire "gno.land/p/nt/urequire/v0"
)

func TestAddress(cur realm, t *testing.T) {
	uassert.Equal(t, chain.PackageAddress(testDomainPath), Address())
	uassert.Equal(t, cur.Address(), Address())
}

func TestInitializeDomainStore(cur realm, t *testing.T) {
	result := initializeDomainStore(0, cur, store.NewKVStore(cur.Address()))

	s, ok := result.(pdca.IDCAOrderStore)
	urequire.True(t, ok)
	uassert.False(t, s.HasOrders())
}

func TestGetImplementation(cur realm, t *testing.T) {
	tests := []struct {
		name            string
		setup           func(cur realm)
		expectedVersion string
		expectedPanic   string
	}{
		{name: "not initialized", setup: func(cur realm) {}, expectedPanic: "implementation is not initialized"},
		{name: "registered", setup: func(cur realm) { registerMock(cur, "v0") }, expectedVersion: "v0"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)
			tt.setup(cur)

			if tt.expectedPanic != "" {
				uassert.PanicsContains(t, cur, tt.expectedPanic, func() { getImplementation() })
				return
			}

			uassert.Equal(t, tt.expectedVersion, getImplementation().(*mockDCAOrder).version)
		})
	}
}

func TestUpdateImplementation(cur realm, t *testing.T) {
	tests := []struct {
		name            string
		setup           func(cur realm)
		expectedVersion string
		expectedError   string
	}{
		{
			name:          "nothing registered",
			setup:         func(cur realm) {},
			expectedError: "implementation is not initialized",
		},
		{
			name: "version that is not an IDCAOrder",
			setup: func(cur realm) {
				testing.SetRealm(testing.NewCodeRealm(testDomainPath + "/raw"))
				urequire.NoError(t, registerRawInitializer(cross(cur), func(_ int, rlm realm, s any) any { return 1 }))
			},
			expectedError: "impl is not an IDCAOrder",
		},
		{
			name: "version returning nil",
			setup: func(cur realm) {
				testing.SetRealm(testing.NewCodeRealm(testDomainPath + "/raw"))
				urequire.NoError(t, registerRawInitializer(cross(cur), func(_ int, rlm realm, s any) any { return nil }))
			},
			expectedError: "implementation is not initialized",
		},
		{
			name:            "registered implementation",
			setup:           func(cur realm) { registerMock(cur, "v0") },
			expectedVersion: "v0",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)
			tt.setup(cur)

			implementation = nil

			err := updateImplementation()
			if tt.expectedError != "" {
				uassert.ErrorContains(t, err, tt.expectedError)
				uassert.Nil(t, implementation)

				return
			}

			uassert.NoError(t, err)
			uassert.Equal(t, tt.expectedVersion, mockImplementation().version)
		})
	}
}
