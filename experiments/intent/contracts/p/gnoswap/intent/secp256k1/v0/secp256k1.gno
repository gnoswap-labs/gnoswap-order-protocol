package secp256k1

import (
	"crypto/sha256"

	u256 "gno.land/p/gnoswap/uint256/v1"
)

// Verify validates a native Gno secp256k1 signature over message. publicKey
// must be the 33-byte compressed secp256k1 key and signature must be the native
// 64-byte big-endian r||s form. Native key.Sign hashes message once with
// SHA-256; Verify does the same. High-S signatures are rejected, matching the
// native verifier's canonical-signature rule.
//
// Inputs are untrusted: the key is checked for canonical encoding and curve
// membership, and r and s must be in [1,n-1]. The implementation uses public
// data only and is not constant-time. Work is bounded to fixed 256-bit scalar
// loops, fixed 32-byte modexp operands, and fixed 16-entry precomputation
// tables. It performs four 256-bit modular exponentiations (key decompression,
// scalar inversion, batched table inversion, and final projective conversion)
// plus fixed-prime field arithmetic and two uint256 scalar MulMod operations.
// This is an unaudited experimental verifier. Measure complete settlement gas
// against the target chain's cap before relying on it.
func Verify(publicKey, message, signature []byte) bool {
	if len(publicKey) != 33 || len(signature) != 64 {
		return false
	}
	if publicKey[0] != 0x02 && publicKey[0] != 0x03 {
		return false
	}

	var r, s u256.Uint
	r.SetBytes(signature[:32])
	s.SetBytes(signature[32:])
	if r.IsZero() || r.Cmp(&groupOrder) >= 0 || s.IsZero() || s.Cmp(&groupOrder) >= 0 {
		return false
	}
	if s.Cmp(&groupHalfOrder) > 0 {
		return false
	}

	public, ok := decompressPublicKey(publicKey)
	if !ok {
		return false
	}

	digest := sha256.Sum256(message)
	var e, sInverse, u1, u2 u256.Uint
	e.SetBytes(digest[:])
	if !modularExponentiation(&sInverse, &s, &scalarInverseExponent, &groupOrder) {
		return false
	}
	u1.MulMod(&e, &sInverse, &groupOrder)
	u2.MulMod(&r, &sInverse, &groupOrder)

	var gTable, qTable [16]point
	if !jointMultiples(&public, &gTable, &qTable) {
		return false
	}

	// Straus/Shamir joint multiplication with independent 4-bit windows:
	// u1*G + u2*Q. Doubling and mixed addition use Jacobian coordinates, so no
	// inversion occurs in the scalar loop.
	var sum point
	for window := 63; window >= 0; window-- {
		for i := 0; i < 4; i++ {
			pointDouble(&sum, &sum)
		}
		gDigit := scalarNibble(&u1, window)
		if gDigit != 0 {
			pointAddAffine(&sum, &sum, &gTable[gDigit])
		}
		qDigit := scalarNibble(&u2, window)
		if qDigit != 0 {
			pointAddAffine(&sum, &sum, &qTable[qDigit])
		}
	}
	if pointIsInfinity(&sum) {
		return false
	}

	var zInverse, zInverseSquared, affineX, xModuloN u256.Uint
	if !modularExponentiation(&zInverse, &sum.z, &fieldInverseExponent, &fieldPrime) {
		return false
	}
	fieldSquare(&zInverseSquared, &zInverse)
	fieldMul(&affineX, &sum.x, &zInverseSquared)
	xModuloN.Mod(&affineX, &groupOrder)
	return xModuloN.Eq(&r)
}

// decompressPublicKey validates the compressed encoding and decompresses it
// using y=(x^3+7)^((p+1)/4) mod p. Since p=3 mod 4, this exponent yields a
// square root exactly when the curve equation has a point at x; the subsequent
// square check rejects non-residues. The prefix selects the root parity.
func decompressPublicKey(encoded []byte) (point, bool) {
	var x u256.Uint
	x.SetBytes(encoded[1:])
	if x.Cmp(&fieldPrime) >= 0 {
		return point{}, false
	}

	var xSquared, rhs u256.Uint
	fieldSquare(&xSquared, &x)
	fieldMul(&rhs, &xSquared, &x)
	fieldAdd(&rhs, &rhs, &fieldSeven)

	var y u256.Uint
	if !modularExponentiation(&y, &rhs, &fieldSqrtExponent, &fieldPrime) {
		return point{}, false
	}
	var check u256.Uint
	fieldSquare(&check, &y)
	if !check.Eq(&rhs) {
		return point{}, false
	}

	wantOdd := encoded[0] == 0x03
	isOdd := y[0]&1 == 1
	if wantOdd != isOdd {
		if y.IsZero() {
			return point{}, false
		}
		y.Sub(&fieldPrime, &y)
	}
	return pointFromAffine(&x, &y), true
}
