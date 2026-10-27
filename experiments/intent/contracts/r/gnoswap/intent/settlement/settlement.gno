// Experimental signed-order settlement; no auction or filler reward policy.
// The secp256k1 verifier is unaudited and is being measured on the unmodified VM.
package settlement

import (
	"bytes"
	"chain"
	"chain/runtime"
	"crypto/bech32"
	"encoding/hex"
	"strconv"
	"time"

	order "gno.land/p/gnoswap/intent/order/v0"
	secp "gno.land/p/gnoswap/intent/secp256k1/v0"
	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/router"
)

const packagePath = "gno.land/r/gnoswap/intent/settlement"

type fillState struct {
	digest    string
	filled    int64
	cancelled bool
}

var fills = make(map[string]fillState)
var executing bool

func Address() address { return chain.PackageAddress(packagePath) }

func GetFilled(owner address, nonce uint64) int64  { return fills[stateKey(owner, nonce)].filled }
func IsCancelled(owner address, nonce uint64) bool { return fills[stateKey(owner, nonce)].cancelled }

// Cancel invalidates a nonce, including orders not yet submitted on-chain.
func Cancel(cur realm, nonce uint64) {
	assertUnlocked()
	common.AssertIsNotHandleNativeCoin()
	owner := cur.Previous().Address()
	key := stateKey(owner, nonce)
	state := fills[key]
	state.cancelled = true
	fills[key] = state
	chain.Emit("IntentCancelled", "owner", owner.String(), "nonce", strconv.FormatUint(nonce, 10))
}

// Execute consumes approved owner input only when the signed order permits the
// fill. The filler selects the route and split at execution, not at signing.
// All Router-net output is paid to the signed recipient; the filler cannot
// substitute a recipient or retain positive slippage. It pays its own tx gas.
func Execute(cur realm, owner, recipient address, tokenIn, tokenOut string, amountIn, minAmountOut int64, nonce uint64, expiresAt int64, publicKey, signatureHex string, fillAmount int64, routeArr, quoteArr string) (int64, int64) {
	assertUnlocked()
	common.AssertIsNotHandleNativeCoin()
	if !owner.IsValid() || !recipient.IsValid() || recipient == Address() || owner == Address() {
		panic("[INTENT-002] invalid owner or recipient")
	}
	if tokenIn == tokenOut {
		panic("[INTENT-003] identical tokens")
	}
	minimum, err := order.MinimumOutput(amountIn, minAmountOut, fillAmount)
	if err != nil {
		panic(err.Error())
	}
	if time.Now().Unix() >= expiresAt {
		panic("[INTENT-004] expired")
	}

	key := stateKey(owner, nonce)
	state := fills[key]
	if state.cancelled {
		panic("[INTENT-005] cancelled")
	}
	if fillAmount > amountIn-state.filled {
		panic("[INTENT-006] overfill")
	}
	message := order.SigningBytes(runtime.ChainID(), packagePath, owner, recipient, tokenIn, tokenOut, amountIn, minAmountOut, nonce, expiresAt)
	digest := order.Hash(message)
	if state.digest != "" && state.digest != digest {
		panic("[INTENT-007] nonce bound to different order")
	}
	verifyOwnerSignature(owner, publicKey, message, signatureHex)

	// Lock before token-registry or token callbacks; every mutator shares it.
	executing = true
	common.MustRegistered(tokenIn, tokenOut)
	custody := Address()
	inputBefore := common.BalanceOf(tokenIn, custody)
	outputBefore := common.BalanceOf(tokenOut, custody)
	state.digest = digest
	state.filled += fillAmount
	fills[key] = state

	// Failure after this pull must revert the input, allowance, nonce and lock
	// at the transaction boundary; the node integration tests exercise that.
	common.SafeGRC20TransferFrom(0, cur, tokenIn, owner, custody, fillAmount)
	routerAddress := chain.PackageAddress("gno.land/r/gnoswap/router")
	common.SafeGRC20Approve(0, cur, tokenIn, routerAddress, fillAmount)
	actualInputText, actualOutputText := router.ExactInSwapRoute(
		cross(cur), tokenIn, tokenOut, strconv.FormatInt(fillAmount, 10),
		routeArr, quoteArr, strconv.FormatInt(minimum, 10), expiresAt, "",
	)
	common.SafeGRC20Approve(0, cur, tokenIn, routerAddress, 0)
	actualInput, inputErr := strconv.ParseInt(actualInputText, 10, 64)
	actualOutput, outputErr := strconv.ParseInt(actualOutputText, 10, 64)
	if inputErr != nil || actualInput != fillAmount || outputErr != nil || actualOutput < minimum {
		panic("[INTENT-008] invalid Router result")
	}
	inputAfter := common.BalanceOf(tokenIn, custody)
	outputAfter := common.BalanceOf(tokenOut, custody)
	if inputAfter != inputBefore || outputAfter < outputBefore || outputAfter-outputBefore != actualOutput {
		panic("[INTENT-009] custody balance mismatch")
	}
	common.SafeGRC20Transfer(0, cur, tokenOut, recipient, actualOutput)
	if common.BalanceOf(tokenOut, custody) != outputBefore {
		panic("[INTENT-009] output not fully paid")
	}
	executing = false
	chain.Emit("IntentFilled",
		"owner", owner.String(), "recipient", recipient.String(),
		"filler", cur.Previous().Address().String(), "nonce", strconv.FormatUint(nonce, 10),
		"orderHash", digest, "input", actualInputText, "output", actualOutputText,
		"filledInput", strconv.FormatInt(state.filled, 10),
		"routeArr", routeArr, "quoteArr", quoteArr,
	)
	return actualInput, actualOutput
}

func verifyOwnerSignature(owner address, publicKey string, message []byte, signatureHex string) {
	// Native gpub uses Amino's protobuf-style Any envelope: the secp256k1
	// type URL followed by its compressed-key byte field. Accept the native
	// canonical envelope, then use the chain's own decoder for the address.
	const prefix = "\x0a\x13/tm.PubKeySecp256k1\x12\x23\x0a\x21"
	const keyBytes = len(prefix) + 33
	const encodedLength = len("gpub") + 1 + (keyBytes*8+4)/5 + 6
	if len(publicKey) != encodedLength {
		panic("[INTENT-010] invalid secp256k1 public key")
	}
	// Native gpub exceeds Bech32's generic 90-character address limit.
	hrp, words, err := bech32.DecodeNoLimit(publicKey)
	if err != nil || hrp != "gpub" {
		panic("[INTENT-010] invalid secp256k1 public key")
	}
	encoded, err := bech32.ConvertBits(words, 5, 8, false)
	if err != nil || len(encoded) != keyBytes || !bytes.Equal(encoded[:len(prefix)], []byte(prefix)) {
		panic("[INTENT-010] invalid secp256k1 public key")
	}
	derived, err := chain.PubKeyAddress(publicKey)
	if err != nil || derived != owner {
		panic("[INTENT-011] public key does not match owner")
	}
	if len(signatureHex) != 128 {
		panic("[INTENT-012] invalid signature")
	}
	signature, err := hex.DecodeString(signatureHex)
	if err != nil || !secp.Verify(encoded[len(prefix):], message, signature) {
		panic("[INTENT-012] invalid signature")
	}
}

func assertUnlocked() {
	if executing {
		panic("[INTENT-013] reentrant call")
	}
}

func stateKey(owner address, nonce uint64) string {
	return owner.String() + ":" + strconv.FormatUint(nonce, 10)
}
