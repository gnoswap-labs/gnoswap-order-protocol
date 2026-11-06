package dca

import (
	"strings"
	"testing"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
	ufmt "gno.land/p/nt/ufmt/v0"
)

var testOwnerAddr = testutils.TestAddress("owner")

// proxyCall is one proxy entry point: call invokes it and formats its
// results, and expectedCall is the call the implementation must receive.
// Crossing entry points abort; getters panic in the caller's realm.
type proxyCall struct {
	name           string
	crossing       bool
	call           func(cur realm) string
	expectedCall   string
	expectedResult string
}

func proxyCalls() []proxyCall {
	return []proxyCall{
		{
			name:     "CreateOrder",
			crossing: true,
			call: func(cur realm) string {
				return ufmt.Sprintf("%d", CreateOrder(cross(cur), "in", "out", 86400, 3600, 100, 5))
			},
			expectedCall:   "CreateOrder(in,out,86400,3600,100,5)",
			expectedResult: "11",
		},
		{
			name:     "CancelOrder",
			crossing: true,
			call: func(cur realm) string {
				refunded, claimed := CancelOrder(cross(cur), 7)
				return ufmt.Sprintf("%d,%d", refunded, claimed)
			},
			expectedCall:   "CancelOrder(7)",
			expectedResult: "12,13",
		},
		{
			name:           "Claim",
			crossing:       true,
			call:           func(cur realm) string { return ufmt.Sprintf("%d", Claim(cross(cur), 8)) },
			expectedCall:   "Claim(8)",
			expectedResult: "14",
		},
		{
			name:     "ExecuteGroup",
			crossing: true,
			call: func(cur realm) string {
				in, out := ExecuteGroup(cross(cur), "g", 1000, 990, 3)
				return ufmt.Sprintf("%d,%d", in, out)
			},
			expectedCall:   "ExecuteGroup(g,1000,990,3)",
			expectedResult: "15,16",
		},
		{
			name:     "ClaimGroupOrders",
			crossing: true,
			call: func(cur realm) string {
				count, cursor := ClaimGroupOrders(cross(cur), "g", 4, 10)
				return ufmt.Sprintf("%d,%d", count, cursor)
			},
			expectedCall:   "ClaimGroupOrders(g,4,10)",
			expectedResult: "17,18",
		},
		{
			name:     "SetExecutionFeeRate",
			crossing: true,
			call: func(cur realm) string {
				SetExecutionFeeRate(cross(cur), 30)
				return ""
			},
			expectedCall: "SetExecutionFeeRate(30)",
		},
		{
			name:     "AddWhitelistedPool",
			crossing: true,
			call: func(cur realm) string {
				AddWhitelistedPool(cross(cur), "a:b:500")
				return ""
			},
			expectedCall: "AddWhitelistedPool(a:b:500)",
		},
		{
			name:     "RemoveWhitelistedPool",
			crossing: true,
			call: func(cur realm) string {
				RemoveWhitelistedPool(cross(cur), "a:b:500")
				return ""
			},
			expectedCall: "RemoveWhitelistedPool(a:b:500)",
		},
		{
			name:     "SetSlotStep",
			crossing: true,
			call: func(cur realm) string {
				SetSlotStep(cross(cur), 86400, 1800)
				return ""
			},
			expectedCall: "SetSlotStep(86400,1800)",
		},
		{
			name:     "SetOrderLimits",
			crossing: true,
			call: func(cur realm) string {
				SetOrderLimits(cross(cur), 2, 300)
				return ""
			},
			expectedCall: "SetOrderLimits(2,300)",
		},
		{
			name:     "AddAllowedInterval",
			crossing: true,
			call: func(cur realm) string {
				AddAllowedInterval(cross(cur), 120)
				return ""
			},
			expectedCall: "AddAllowedInterval(120)",
		},
		{
			name:     "RemoveAllowedInterval",
			crossing: true,
			call: func(cur realm) string {
				RemoveAllowedInterval(cross(cur), 60)
				return ""
			},
			expectedCall: "RemoveAllowedInterval(60)",
		},
		{
			name:     "SetMinExecutionGapRate",
			crossing: true,
			call: func(cur realm) string {
				SetMinExecutionGapRate(cross(cur), 2500)
				return ""
			},
			expectedCall: "SetMinExecutionGapRate(2500)",
		},
		{
			name:     "SetMaxClaimBatchSize",
			crossing: true,
			call: func(cur realm) string {
				SetMaxClaimBatchSize(cross(cur), 40)
				return ""
			},
			expectedCall: "SetMaxClaimBatchSize(40)",
		},
		{
			name: "GetConfig",
			call: func(cur realm) string {
				return ufmt.Sprintf("%d", GetConfig().MinAmountPerExecution())
			},
			expectedCall:   "GetConfig()",
			expectedResult: "3",
		},
		{
			name: "GetOrder",
			call: func(cur realm) string {
				order, err := GetOrder(9)
				return ufmt.Sprintf("%v,%s", order == nil, err.Error())
			},
			expectedCall:   "GetOrder(9)",
			expectedResult: "true,order 9",
		},
		{
			name:           "GetClaimableAmount",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetClaimableAmount(9)) },
			expectedCall:   "GetClaimableAmount(9)",
			expectedResult: "19",
		},
		{
			name: "GetOrderIDsByOwner",
			call: func(cur realm) string {
				return ufmt.Sprintf("%d", len(GetOrderIDsByOwner(testOwnerAddr, 2, 3)))
			},
			expectedCall:   "GetOrderIDsByOwner(" + testOwnerAddr.String() + ",2,3)",
			expectedResult: "2",
		},
		{
			name: "GetOrderIDsByGroup",
			call: func(cur realm) string {
				return ufmt.Sprintf("%d", len(GetOrderIDsByGroup("g", 2, 3)))
			},
			expectedCall:   "GetOrderIDsByGroup(g,2,3)",
			expectedResult: "1",
		},
		{
			name: "GetGroup",
			call: func(cur realm) string {
				group, err := GetGroup("g")
				return ufmt.Sprintf("%v,%s", group == nil, err.Error())
			},
			expectedCall:   "GetGroup(g)",
			expectedResult: "true,group g",
		},
		{
			name: "GetGroupIDs",
			call: func(cur realm) string {
				return strings.Join(GetGroupIDs(1, 2), "|")
			},
			expectedCall:   "GetGroupIDs(1,2)",
			expectedResult: "a|b",
		},
		{
			name: "GetExecutableGroups",
			call: func(cur realm) string {
				groups, err := GetExecutableGroups("c", 4)
				return ufmt.Sprintf("%d,%v", len(groups), err)
			},
			expectedCall:   "GetExecutableGroups(c,4)",
			expectedResult: "0,<nil>",
		},
		{
			name: "GetExecutionLogs",
			call: func(cur realm) string {
				logs, err := GetExecutionLogs(9, 5)
				return ufmt.Sprintf("%d,%v", len(logs), err)
			},
			expectedCall:   "GetExecutionLogs(9,5)",
			expectedResult: "0,<nil>",
		},
		{
			name:           "GetPendingExecutionFeeAmount",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetPendingExecutionFeeAmount("tok")) },
			expectedCall:   "GetPendingExecutionFeeAmount(tok)",
			expectedResult: "20",
		},
		{
			name:           "GetExecutionQuote",
			call:           func(cur realm) string { return GetExecutionQuote("g") },
			expectedCall:   "GetExecutionQuote(g)",
			expectedResult: "quote",
		},
		{
			name:           "IsWhitelistedPool",
			call:           func(cur realm) string { return ufmt.Sprintf("%v", IsWhitelistedPool("a:b:500")) },
			expectedCall:   "IsWhitelistedPool(a:b:500)",
			expectedResult: "true",
		},
		{
			name:           "GetWhitelistedPools",
			call:           func(cur realm) string { return strings.Join(GetWhitelistedPools(1, 2), "|") },
			expectedCall:   "GetWhitelistedPools(1,2)",
			expectedResult: "p1|p2",
		},
	}
}

func TestProxyRequiresImplementation(cur realm, t *testing.T) {
	// Without a registered version the proxy refuses every call.
	for _, tt := range proxyCalls() {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)

			if tt.crossing {
				uassert.AbortsContains(t, cur, "implementation is not initialized", func() { tt.call(cur) })
				return
			}

			uassert.PanicsWithMessage(t, cur, "implementation is not initialized", func() { tt.call(cur) })
		})
	}
}

func TestProxyForwardsToImplementation(cur realm, t *testing.T) {
	for _, tt := range proxyCalls() {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			resetTestState(cur, t)
			registerMock(cur, "v0")
			testing.SetRealm(testing.NewUserRealm(testOwnerAddr))

			uassert.Equal(t, tt.expectedResult, tt.call(cur))
			uassert.Equal(t, tt.expectedCall, mockImplementation().lastCall)
		})
	}
}

func TestProxyForwardsToTheActiveVersion(cur realm, t *testing.T) {
	resetTestState(cur, t)
	registerMock(cur, "v0")
	registerMock(cur, "v1")

	v0 := mockImplementation()

	testing.SetRealm(testing.NewUserRealm(testAdminAddr))
	UpgradeImpl(cross(cur), testDomainPath+"/v1")
	GetClaimableAmount(1)

	uassert.Equal(t, "v1", mockImplementation().version)
	uassert.Equal(t, "GetClaimableAmount(1)", mockImplementation().lastCall)
	uassert.Equal(t, "", v0.lastCall)
}
