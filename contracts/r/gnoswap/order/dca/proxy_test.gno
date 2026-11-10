package dca

import (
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
			name:     "ForceCancelOrder",
			crossing: true,
			call: func(cur realm) string {
				refunded, claimed := ForceCancelOrder(cross(cur), 7)
				return ufmt.Sprintf("%d,%d", refunded, claimed)
			},
			expectedCall:   "ForceCancelOrder(7)",
			expectedResult: "21,22",
		},
		{
			name:     "CollectPendingExecutionFee",
			crossing: true,
			call: func(cur realm) string {
				forwarded, pending := CollectPendingExecutionFee(cross(cur), "a")
				return ufmt.Sprintf("%d,%d", forwarded, pending)
			},
			expectedCall:   "CollectPendingExecutionFee(a)",
			expectedResult: "23,24",
		},
		{
			name:     "SetTokenMinAmountPerExecution",
			crossing: true,
			call: func(cur realm) string {
				SetTokenMinAmountPerExecution(cross(cur), "a", 5)
				return ""
			},
			expectedCall: "SetTokenMinAmountPerExecution(a,5)",
		},
		{
			name:     "SetPairPriceLimit",
			crossing: true,
			call: func(cur realm) string {
				SetPairPriceLimit(cross(cur), "a", "b", "123")
				return ""
			},
			expectedCall: "SetPairPriceLimit(a,b,123)",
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
			name:     "SetMaxPoolPriceDeviationRate",
			crossing: true,
			call: func(cur realm) string {
				SetMaxPoolPriceDeviationRate(cross(cur), 2000)
				return ""
			},
			expectedCall: "SetMaxPoolPriceDeviationRate(2000)",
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
			name:           "GetNextOrderID",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetNextOrderID()) },
			expectedCall:   "GetNextOrderID()",
			expectedResult: "21",
		},
		{
			name:           "ExistsOrder",
			call:           func(cur realm) string { return ufmt.Sprintf("%v", ExistsOrder(9)) },
			expectedCall:   "ExistsOrder(9)",
			expectedResult: "true",
		},
		{
			name:           "GetOrders",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetOrders().Size()) },
			expectedCall:   "GetOrders()",
			expectedResult: "1",
		},
		{
			name:           "GetOrdersByOwner",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetOrdersByOwner().Size()) },
			expectedCall:   "GetOrdersByOwner()",
			expectedResult: "2",
		},
		{
			name:           "GetExecutionFeeRate",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetExecutionFeeRate()) },
			expectedCall:   "GetConfig()",
			expectedResult: "0",
		},
		{
			name:           "GetMaxExecutionCount",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetMaxExecutionCount()) },
			expectedCall:   "GetConfig()",
			expectedResult: "30",
		},
		{
			name:           "GetAllowedIntervals",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetAllowedIntervals()[0]) },
			expectedCall:   "GetConfig()",
			expectedResult: "60",
		},
		{
			name:           "IsAllowedInterval",
			call:           func(cur realm) string { return ufmt.Sprintf("%v", IsAllowedInterval(60)) },
			expectedCall:   "GetConfig()",
			expectedResult: "true",
		},
		{
			name:           "GetSlotStep",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetSlotStep(60)) },
			expectedCall:   "GetConfig()",
			expectedResult: "60",
		},
		{
			name:           "GetMaxPoolPriceDeviationRate",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetMaxPoolPriceDeviationRate()) },
			expectedCall:   "GetConfig()",
			expectedResult: "0",
		},
		{
			name:           "GetMinExecutionGapRate",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetMinExecutionGapRate()) },
			expectedCall:   "GetConfig()",
			expectedResult: "0",
		},
		{
			name:           "GetMaxClaimBatchSize",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetMaxClaimBatchSize()) },
			expectedCall:   "GetConfig()",
			expectedResult: "0",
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
			name:           "GetGroups",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetGroups().Size()) },
			expectedCall:   "GetGroups()",
			expectedResult: "4",
		},
		{
			name:           "GetGroupRoundMarks",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetGroupRoundMarks("g").Size()) },
			expectedCall:   "GetGroupRoundMarks(g)",
			expectedResult: "5",
		},
		{
			name:           "GetOrdersByGroup",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetOrdersByGroup().Size()) },
			expectedCall:   "GetOrdersByGroup()",
			expectedResult: "6",
		},
		{
			name:           "GetOrderAmountsByGroup",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetOrderAmountsByGroup().Size()) },
			expectedCall:   "GetOrderAmountsByGroup()",
			expectedResult: "10",
		},
		{
			name:           "GetScheduledGroups",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetScheduledGroups().Size()) },
			expectedCall:   "GetScheduledGroups()",
			expectedResult: "7",
		},
		{
			name:           "ExistsGroup",
			call:           func(cur realm) string { return ufmt.Sprintf("%v", ExistsGroup("g")) },
			expectedCall:   "ExistsGroup(g)",
			expectedResult: "true",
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
			name: "GetOrderExecutionLogs",
			call: func(cur realm) string {
				logs, err := GetOrderExecutionLogs(9, 5)
				return ufmt.Sprintf("%d,%v", len(logs), err)
			},
			expectedCall:   "GetOrderExecutionLogs(9,5)",
			expectedResult: "0,<nil>",
		},
		{
			name:           "GetExecutionLogs",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetExecutionLogs().Size()) },
			expectedCall:   "GetExecutionLogs()",
			expectedResult: "3",
		},
		{
			name:           "GetPendingExecutionFees",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetPendingExecutionFees().Size()) },
			expectedCall:   "GetPendingExecutionFees()",
			expectedResult: "8",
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
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetWhitelistedPools().Size()) },
			expectedCall:   "GetWhitelistedPools()",
			expectedResult: "9",
		},
		{
			name:           "GetTokenMinAmountPerExecution",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetTokenMinAmountPerExecution("a")) },
			expectedCall:   "GetTokenMinAmountPerExecution(a)",
			expectedResult: "23",
		},
		{
			name:           "GetMinAmountPerExecution",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetMinAmountPerExecution("a")) },
			expectedCall:   "GetMinAmountPerExecution(a)",
			expectedResult: "24",
		},
		{
			name:           "GetTokenMinAmountsPerExecution",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetTokenMinAmountsPerExecution().Size()) },
			expectedCall:   "GetTokenMinAmountsPerExecution()",
			expectedResult: "10",
		},
		{
			name: "GetPairPriceLimit",
			call: func(cur realm) string {
				limit, updatedAt := GetPairPriceLimit("a", "b")
				return ufmt.Sprintf("%s,%d", limit, updatedAt)
			},
			expectedCall:   "GetPairPriceLimit(a,b)",
			expectedResult: "25,26",
		},
		{
			name: "GetPairPriceLimit unset",
			call: func(cur realm) string {
				limit, updatedAt := GetPairPriceLimit("missing", "b")
				return ufmt.Sprintf("%s,%d", limit, updatedAt)
			},
			expectedCall:   "GetPairPriceLimit(missing,b)",
			expectedResult: "0,0",
		},
		{
			name:           "GetPairPriceLimits",
			call:           func(cur realm) string { return ufmt.Sprintf("%d", GetPairPriceLimits().Size()) },
			expectedCall:   "GetPairPriceLimits()",
			expectedResult: "11",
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
