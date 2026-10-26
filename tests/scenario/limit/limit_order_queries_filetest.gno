// PKGPATH: gno.land/r/demo/main

package main

import (
	"strings"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"
	ufmt "gno.land/p/nt/ufmt/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/limit/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	lo "gno.land/r/gnoswap/order/limit"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/onbloc/foo"
)

const (
	fee500     uint32 = 500
	maxApprove int64  = 9223372036854775806
)

var (
	adminAddr, _ = access.GetAddress(prbac.ROLE_ADMIN.String())
	adminRealm   = testing.NewUserRealm(adminAddr)
	aliceAddr    = testutils.TestAddress("query-alice")
	aliceRealm   = testing.NewUserRealm(aliceAddr)
	bobAddr      = testutils.TestAddress("query-bob")
	bobRealm     = testing.NewUserRealm(bobAddr)
	fooPath      = "gno.land/r/onbloc/foo.FOO"
	barPath      = "gno.land/r/onbloc/bar.BAR"
)

func main(cur realm) {
	poolAddr := access.MustGetAddress(prbac.ROLE_POOL.String())
	testing.SetRealm(adminRealm)
	gns.Approve(cross(cur), poolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(cur), barPath, fooPath, fee500, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	foo.Transfer(cross(cur), aliceAddr, 10000)
	foo.Transfer(cross(cur), bobAddr, 10000)
	path := pool.GetPoolPath(barPath, fooPath, fee500)
	expiry := time.Now().Unix() + 3600

	testing.SetRealm(aliceRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	aliceFooBefore := foo.BalanceOf(aliceAddr)
	id1 := lo.CreateOrder(cross(cur), path, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(bobRealm)
	foo.Approve(cross(cur), lo.Address(), maxApprove)
	bobFooBefore := foo.BalanceOf(bobAddr)
	id2 := lo.CreateOrder(cross(cur), path, fooPath, barPath, 1000, 900, 0, expiry)

	testing.SetRealm(aliceRealm)
	id3 := lo.CreateOrder(cross(cur), path, fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(bobRealm)
	id4 := lo.CreateOrder(cross(cur), path, fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(aliceRealm)
	id5 := lo.CreateOrder(cross(cur), path, fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(bobRealm)
	id6 := lo.CreateOrder(cross(cur), path, fooPath, barPath, 1000, 900, 0, expiry)
	testing.SetRealm(aliceRealm)
	id7 := lo.CreateOrder(cross(cur), path, fooPath, barPath, 1000, 900, 0, expiry)
	eq(uint64(1), id1)
	eq(uint64(2), id2)
	eq(uint64(3), id3)
	eq(uint64(4), id4)
	eq(uint64(5), id5)
	eq(uint64(6), id6)
	eq(uint64(7), id7)

	eq(int64(1000), lo.CancelOrder(cross(cur), id3))
	testing.SetRealm(bobRealm)
	eq(int64(1000), lo.CancelOrder(cross(cur), id4))
	eq(aliceFooBefore-3000, foo.BalanceOf(aliceAddr))
	eq(bobFooBefore-2000, foo.BalanceOf(bobAddr))

	// Global pages advance by ID despite interleaved owners and retained terminal history.
	eq("1,2,3", lo.GetOrderIDs(0, 3))
	eq("4,5,6", lo.GetOrderIDs(3, 3))
	eq("7", lo.GetOrderIDs(6, 3))
	eq("", lo.GetOrderIDs(7, 3))
	eq("", lo.GetOrderIDs(0, 0))

	// Owner pages use the same cursor contract and omit every other owner's IDs.
	eq("1,3", lo.GetOrderIDsByOwner(aliceAddr, 0, 2))
	eq("5,7", lo.GetOrderIDsByOwner(aliceAddr, 3, 2))
	eq("", lo.GetOrderIDsByOwner(aliceAddr, 7, 2))
	eq("2", lo.GetOrderIDsByOwner(bobAddr, 0, 1))
	eq("4,6", lo.GetOrderIDsByOwner(bobAddr, 2, 2))
	eq("", lo.GetOrderIDsByOwner(bobAddr, 6, 2))
	eq("", lo.GetOrderIDsByOwner(testutils.TestAddress("query-empty"), 0, 10))

	// Both owner and global listings keep cancelled orders, with JSON exposing final accounting.
	eq("CANCELLED", field(lo.GetOrderJSON(id3), "status"))
	eq("1000", field(lo.GetOrderJSON(id3), "refundedInput"))
	eq("0", field(lo.GetOrderJSON(id3), "remainingInput"))
	eq(aliceAddr.String(), field(lo.GetOrderJSON(id3), "owner"))
	eq("CANCELLED", field(lo.GetOrderJSON(id4), "status"))
	eq("1000", field(lo.GetOrderJSON(id4), "refundedInput"))
	eq(bobAddr.String(), field(lo.GetOrderJSON(id4), "owner"))
	eq("ACTIVE", field(lo.GetOrderJSON(id5), "status"))
	eq("", lo.GetOrderJSON(999))
}

func field(jsonText string, key string) string {
	marker := `"` + key + `":"`
	start := strings.Index(jsonText, marker)
	if start < 0 {
		panic("missing field " + key + " in " + jsonText)
	}
	start += len(marker)
	end := strings.Index(jsonText[start:], `"`)
	if end < 0 {
		panic("unterminated field " + key + " in " + jsonText)
	}
	return jsonText[start : start+end]
}

func eq(want, got any) {
	if want != got {
		panic(ufmt.Sprintf("assertion failed: want %v, got %v", want, got))
	}
}
