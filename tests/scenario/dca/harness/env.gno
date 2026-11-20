package harness

import (
	"chain/runtime"
	"strconv"
	"testing"
	"time"

	testutils "gno.land/p/nt/testutils/v0"

	"gno.land/p/gnoswap/gnsmath/v1"
	prbac "gno.land/p/gnoswap/rbac/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"

	_ "gno.land/r/gnoswap/common/v1"
	_ "gno.land/r/gnoswap/order/dca/impl/v0"
	_ "gno.land/r/gnoswap/pool/v1"
	_ "gno.land/r/gnoswap/position/v1"
	_ "gno.land/r/gnoswap/protocol_fee/v1"
	rbac "gno.land/r/gnoswap/rbac/v1"

	"gno.land/r/gnoswap/access/v1"
	"gno.land/r/gnoswap/gns"
	dca "gno.land/r/gnoswap/order/dca"
	"gno.land/r/gnoswap/order/keeper"
	"gno.land/r/gnoswap/order/whitelist"
	pool "gno.land/r/gnoswap/pool"
	position "gno.land/r/gnoswap/position"
	"gno.land/r/onbloc/bar"
	"gno.land/r/onbloc/foo"
)

const (
	Fee500  uint32 = 500
	Fee3000 uint32 = 3000

	Minute int64 = 60
	Hour   int64 = 3600
	Day    int64 = 86400

	BPS int64 = 10_000

	FooPath = "gno.land/r/onbloc/foo.FOO"
	BarPath = "gno.land/r/onbloc/bar.BAR"

	maxApprove  int64 = 9223372036854775806
	faucetFunds int64 = 1_000_000_000_000
)

var (
	AdminAddr, _       = access.GetAddress(prbac.ROLE_ADMIN.String())
	AdminRealm         = testing.NewUserRealm(AdminAddr)
	PoolAddr, _        = access.GetAddress(prbac.ROLE_POOL.String())
	ProtocolFeeAddr, _ = access.GetAddress(prbac.ROLE_PROTOCOL_FEE.String())
	KeeperAddr         = testutils.TestAddress("keeper")
	KeeperRealm        = testing.NewUserRealm(KeeperAddr)

	self address // this realm, the users' faucet
)

func init(cur realm) {
	self = cur.Address()
	names[AdminAddr] = "admin"
	names[KeeperAddr] = "keeper"
}

// User returns the user realm of a test account name.
func User(name string) runtime.Realm {
	addr := testutils.TestAddress(name)
	names[addr] = name

	return testing.NewUserRealm(addr)
}

// GroupID formats a group ID like pdca.MakeGroupID.
func GroupID(inputToken string, outputToken string, interval int64, slotOffset int64) string {
	return inputToken + ":" + outputToken + ":" + strconv.FormatInt(interval, 10) + ":" + strconv.FormatInt(slotOffset, 10)
}

// FooBar is the ID of the FOO -> BAR group of an interval at slot 0.
func FooBar(interval int64) string { return GroupID(FooPath, BarPath, interval, 0) }

// BarFoo is the ID of the BAR -> FOO group of an interval at slot 0.
func BarFoo(interval int64) string { return GroupID(BarPath, FooPath, interval, 0) }

// Setup, called as admin, funds the users' faucet, grants KeeperAddr the
// DCA keeper role (rounds are keeper-only from deployment), and creates the
// BAR/FOO 0.05% pool at tick 0 with 10M liquidity in [-10000, 10000].
func Setup(_ int, rlm realm) {
	SetupFaucet(0, rlm)
	GrantKeeper(0, rlm, KeeperAddr)
	CreatePool(0, rlm, Fee500)
	Mint(0, rlm, Fee500, "10000000", -10000, 10000)
}

// SetupFaucet, called as admin, moves FOO and BAR to the users' faucet.
func SetupFaucet(_ int, rlm realm) {
	RegisterFeeCaller(0, rlm)
	foo.Transfer(cross(rlm), self, faucetFunds)
	bar.Transfer(cross(rlm), self, faucetFunds)
}

// RegisterFeeCaller, called as admin, authorizes the DCA proxy to forward fees.
func RegisterFeeCaller(_ int, rlm realm) {
	if roleAddress, err := rbac.GetRoleAddress("order_dca"); err == nil {
		if roleAddress != dca.Address() {
			panic("order_dca role is not registered to the DCA proxy")
		}

		return
	}

	rbac.RegisterRole(cross(rlm), "order_dca", dca.Address())
}

// GrantKeeper, called as admin, grants the DCA keeper role.
func GrantKeeper(_ int, rlm realm, addr address) {
	keeper.GrantRole(cross(rlm), keeper.DCAKeeperRole, addr)
	Ok(keeper.HasRole(keeper.DCAKeeperRole, addr), "keeper role granted")
	Info("GrantRole DCAKeeperRole to " + Name(addr))
}

// CreatePool, called as admin, creates and whitelists the BAR/FOO pool of a
// fee tier at tick 0, and sets LoosePriceLimit in both directions of the pair.
func CreatePool(_ int, rlm realm, fee uint32) {
	gns.Approve(cross(rlm), PoolAddr, pool.GetPoolCreationFee())
	pool.CreatePool(cross(rlm), BarPath, FooPath, fee, gnsmath.TickMathGetSqrtRatioAtTick(0).ToString())
	whitelist.AddWhitelistedPool(cross(rlm), whitelist.TargetDCA, pool.GetPoolPath(BarPath, FooPath, fee))
	dca.SetPairPriceLimit(cross(rlm), FooPath, BarPath, LoosePriceLimit)
	dca.SetPairPriceLimit(cross(rlm), BarPath, FooPath, LoosePriceLimit)
	// LoosePriceLimit sits far from every pool price.
	dca.SetMaxPoolPriceDeviationRate(cross(rlm), 0)
	// Scenarios skip days between rounds without a manager refreshing limits.
	dca.SetMaxPairPriceLimitAge(cross(rlm), MaxPairPriceLimitAge)
}

// LoosePriceLimit is a pair price limit of one 2^-128 output unit per input
// unit: it converts to a swap price limit far outside the scenario pools'
// liquidity, so rounds sell their whole input as without a limit. CreatePool
// also turns the pool price deviation check off, as such a limit sits far from
// every pool price. Scenarios about the limit itself set their own.
const LoosePriceLimit = "1"

// MaxPairPriceLimitAge is the largest Config.MaxPairPriceLimitAge, seven
// days in seconds; CreatePool sets it so limits outlive the scenario gaps.
// Scenarios that skip longer set the limits again before their rounds.
const MaxPairPriceLimitAge int64 = 7 * 24 * 60 * 60

// DefaultMaxPoolPriceDeviationRate is the v0 starting
// Config.MaxPoolPriceDeviationRate, in basis points.
const DefaultMaxPoolPriceDeviationRate int64 = 2_000

// SetTickZeroPriceLimits, called as admin, sets the FOO/BAR price limit of
// both directions toleranceBps below the rate at tick 0 (one for one),
// before pool fees, as a manager would from an oracle price of 1, and
// restores the default pool price deviation check.
func SetTickZeroPriceLimits(_ int, rlm realm, toleranceBps int64) string {
	limitX128 := u256.MulDiv(
		u256.Zero().Lsh(u256.One(), 128),
		u256.NewUint(uint64(10_000-toleranceBps)),
		u256.NewUint(10_000),
	).ToString()

	dca.SetPairPriceLimit(cross(rlm), FooPath, BarPath, limitX128)
	dca.SetPairPriceLimit(cross(rlm), BarPath, FooPath, limitX128)
	dca.SetMaxPoolPriceDeviationRate(cross(rlm), DefaultMaxPoolPriceDeviationRate)
	Info("SetPairPriceLimit FOO/BAR both ways by admin: " + strconv.FormatInt(toleranceBps, 10) + " bps below the tick-0 rate")

	return limitX128
}

// Mint, called as admin, adds a BAR/FOO position to an existing pool.
func Mint(_ int, rlm realm, fee uint32, liquidity string, tickLower int32, tickUpper int32) {
	foo.Approve(cross(rlm), PoolAddr, maxApprove)
	bar.Approve(cross(rlm), PoolAddr, maxApprove)
	position.Mint(cross(rlm), BarPath, FooPath, fee, tickLower, tickUpper, liquidity, liquidity, "0", "0",
		time.Now().Unix()+3600, rlm.Address(), "")
}

// Fund sends amount of token from the faucet to the current caller and
// approves the DCA escrow for exactly that amount.
func Fund(_ int, rlm realm, token string, amount int64) {
	faucet(cross(rlm), token, rlm.Address(), amount)

	switch token {
	case FooPath:
		foo.Approve(cross(rlm), dca.Address(), amount)
	case BarPath:
		bar.Approve(cross(rlm), dca.Address(), amount)
	default:
		panic("harness: unsupported token " + token)
	}
}

func faucet(cur realm, token string, to address, amount int64) {
	switch token {
	case FooPath:
		foo.Transfer(cross(cur), to, amount)
	case BarPath:
		bar.Transfer(cross(cur), to, amount)
	default:
		panic("harness: unsupported token " + token)
	}
}

// SkipTo advances blocks (5s each) until the unix time is exactly ts.
func SkipTo(ts int64) {
	now := time.Now().Unix()
	Ok(ts >= now && (ts-now)%5 == 0, "harness: cannot skip from "+strconv.FormatInt(now, 10)+" to "+strconv.FormatInt(ts, 10))

	if ts > now {
		testing.SkipHeights((ts - now) / 5)
	}
}

// SkipToNext advances to the model group's next execution time.
func SkipToNext(groupID string) {
	g := ModelGroup(groupID)
	if g.Next > time.Now().Unix() {
		SkipTo(g.Next)
	}
}

// Now returns the current unix time.
func Now() int64 { return time.Now().Unix() }
