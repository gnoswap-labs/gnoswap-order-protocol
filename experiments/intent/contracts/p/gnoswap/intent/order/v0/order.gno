package order

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"

	u256 "gno.land/p/gnoswap/uint256/v1"
)

// SigningBytes binds the order to one chain and settlement realm. Netstrings
// make field boundaries unambiguous even when a token key contains delimiters.
// Route, split percentages and this fill's input are deliberately not signed;
// the settlement enforces the signed total and proportional output floor.
func SigningBytes(chainID, settlementPath string, owner, recipient address, tokenIn, tokenOut string, amountIn, minAmountOut int64, nonce uint64, expiresAt int64) []byte {
	fields := []string{
		"gnoswap-intent-v1", chainID, settlementPath,
		owner.String(), recipient.String(), tokenIn, tokenOut,
		strconv.FormatInt(amountIn, 10), strconv.FormatInt(minAmountOut, 10),
		strconv.FormatUint(nonce, 10), strconv.FormatInt(expiresAt, 10),
	}
	capacity := 0
	for _, field := range fields {
		capacity += len(field) + 24
	}
	result := make([]byte, 0, capacity)
	for _, field := range fields {
		result = append(result, []byte(strconv.Itoa(len(field)))...)
		result = append(result, ':')
		result = append(result, []byte(field)...)
		result = append(result, ',')
	}
	return result
}

func Hash(signingBytes []byte) string {
	digest := sha256.Sum256(signingBytes)
	return hex.EncodeToString(digest[:])
}

// MinimumOutput is the per-fill user-net minimum, rounded up. Inputs are
// positive int64 values, so the product fits in uint256 and the result is no
// greater than minAmountOut. Smaller fills cannot undercut the signed ratio.
func MinimumOutput(amountIn, minAmountOut, fillAmount int64) (int64, error) {
	if amountIn <= 0 || minAmountOut <= 0 || fillAmount <= 0 || fillAmount > amountIn {
		return 0, errors.New("[INTENT-001] invalid amounts")
	}
	minimum := u256.MulDivRoundingUp(
		u256.NewUint(uint64(minAmountOut)),
		u256.NewUint(uint64(fillAmount)),
		u256.NewUint(uint64(amountIn)),
	)
	return int64(minimum.Uint64()), nil
}
