package secp256k1

import (
	"crypto/modexp"
	"math/bits"

	u256 "gno.land/p/gnoswap/uint256/v1"
)

// For p=2^256-c, the low 256 bits of a product plus c times its high
// 256 bits is already congruent to the product modulo p.
const fieldReduction = uint64(0x1000003D1)

// Curve constants are package-private and read-only. Uint stores four
// little-endian uint64 limbs; the hexadecimal constants are written most
// significant limb last.
var (
	fieldPrime = u256.Uint{
		0xFFFFFFFEFFFFFC2F,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	}
	fieldInverseExponent = u256.Uint{
		0xFFFFFFFEFFFFFC2D,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
	}
	fieldSqrtExponent = u256.Uint{
		0xFFFFFFFFBFFFFF0C,
		0xFFFFFFFFFFFFFFFF,
		0xFFFFFFFFFFFFFFFF,
		0x3FFFFFFFFFFFFFFF,
	}
	groupOrder = u256.Uint{
		0xBFD25E8CD0364141,
		0xBAAEDCE6AF48A03B,
		0xFFFFFFFFFFFFFFFE,
		0xFFFFFFFFFFFFFFFF,
	}
	groupHalfOrder = u256.Uint{
		0xDFE92F46681B20A0,
		0x5D576E7357A4501D,
		0xFFFFFFFFFFFFFFFF,
		0x7FFFFFFFFFFFFFFF,
	}
	scalarInverseExponent = u256.Uint{
		0xBFD25E8CD036413F,
		0xBAAEDCE6AF48A03B,
		0xFFFFFFFFFFFFFFFE,
		0xFFFFFFFFFFFFFFFF,
	}
	fieldSeven = u256.Uint{7, 0, 0, 0}
)

// point uses Jacobian coordinates: affine x=X/Z^2 and y=Y/Z^3.
// The point at infinity is represented by Z=0.
type point struct {
	x u256.Uint
	y u256.Uint
	z u256.Uint
}

// Build a transaction-local generator instead of copying a persisted /p/
// composite. Gno's readonly taint otherwise follows the copied coordinates
// into the mutable affine precomputation table when called from a realm.
func generatorPoint() point {
	return point{
		x: u256.Uint{
			0x59F2815B16F81798, 0x029BFCDB2DCE28D9,
			0x55A06295CE870B07, 0x79BE667EF9DCBBAC,
		},
		y: u256.Uint{
			0x9C47D08FFB10D4B8, 0xFD17B448A6855419,
			0x5DA4FBFC0E1108A8, 0x483ADA7726A3C465,
		},
		z: u256.Uint{1, 0, 0, 0},
	}
}

// fieldAdd computes (a+b) mod p without losing the 257th carry bit. Since
// 0<=a,b<p, p-b is in range and the comparison selects either a-(p-b) or a+b.
func fieldAdd(z, a, b *u256.Uint) {
	var gap u256.Uint
	gap.Sub(&fieldPrime, b)
	if a.Cmp(&gap) >= 0 {
		z.Sub(a, &gap)
		return
	}
	z.Add(a, b)
}

// fieldSub computes (a-b) mod p. All operands are reduced field elements.
func fieldSub(z, a, b *u256.Uint) {
	if a.Cmp(b) >= 0 {
		z.Sub(a, b)
		return
	}
	var difference u256.Uint
	difference.Sub(b, a)
	z.Sub(&fieldPrime, &difference)
}

func fieldDouble(z, a *u256.Uint) {
	fieldAdd(z, a, a)
}

func fieldTriple(z, a *u256.Uint) {
	fieldDouble(z, a)
	fieldAdd(z, z, a)
}

// fieldMul multiplies reduced field elements with a fixed-width product and a
// pseudo-Mersenne reduction specialized to p=2^256-c, c=2^32+977. Unlike the
// generic Uint.MulMod path, this does not compute a reciprocal on every field
// multiply. Inputs may alias z: all source limbs are consumed before z is set.
func fieldMul(z, a, b *u256.Uint) {
	// Schoolbook 4x4 limb multiplication gives the exact 512-bit product. For
	// each output limb, a 64x64 product plus the existing limb and carry is at
	// most (2^64-1)^2+2*(2^64-1)=2^128-1, so the accumulated high word cannot
	// overflow.
	var product [8]uint64
	for i := 0; i < 4; i++ {
		var carry uint64
		for j := 0; j < 4; j++ {
			hi, lo := bits.Mul64(a[i], b[j])
			var addCarry uint64
			lo, addCarry = bits.Add64(lo, product[i+j], 0)
			hi += addCarry
			lo, addCarry = bits.Add64(lo, carry, 0)
			hi += addCarry
			product[i+j] = lo
			carry = hi
		}
		// This is the next untouched limb after the row's last partial
		// product; earlier rows end one limb below it.
		product[i+4] = carry
	}

	// Write product=L+H*2^256. Since 2^256 == c (mod p), form
	// T=L+c*H as five limbs. floor(c*H/2^256)<c; adding L contributes
	// at most one carry, so folded[4] is at most c.
	var folded [5]uint64
	var carry uint64
	for i := 0; i < 4; i++ {
		hi, lo := bits.Mul64(product[i+4], fieldReduction)
		var addCarry uint64
		lo, addCarry = bits.Add64(lo, carry, 0)
		hi += addCarry
		folded[i] = lo
		carry = hi
	}
	folded[4] = carry
	carry = 0
	for i := 0; i < 4; i++ {
		folded[i], carry = bits.Add64(folded[i], product[i], carry)
	}
	folded[4] += carry

	// Fold folded[4]*2^256 once more. folded[4]<=c, hence this term is
	// <=c^2<2^66. Adding it to the low 256 bits can carry at most one bit.
	// If that carry is one, the wrapped low value is <c^2; adding c once
	// more is still <2^256, so this final fold cannot carry again.
	hi, lo := bits.Mul64(folded[4], fieldReduction)
	folded[0], carry = bits.Add64(folded[0], lo, 0)
	folded[1], carry = bits.Add64(folded[1], hi, carry)
	folded[2], carry = bits.Add64(folded[2], 0, carry)
	folded[3], carry = bits.Add64(folded[3], 0, carry)
	if carry != 0 {
		folded[0], carry = bits.Add64(folded[0], fieldReduction, 0)
		folded[1], carry = bits.Add64(folded[1], 0, carry)
		folded[2], carry = bits.Add64(folded[2], 0, carry)
		folded[3], carry = bits.Add64(folded[3], 0, carry)
	}

	// The folded value is now below 2^256, so at most one subtraction of
	// p is needed to obtain the canonical residue in [0,p).
	var reduced u256.Uint
	reduced[0], reduced[1], reduced[2], reduced[3] = folded[0], folded[1], folded[2], folded[3]
	if reduced.Cmp(&fieldPrime) >= 0 {
		reduced.Sub(&reduced, &fieldPrime)
	}
	*z = reduced
}

func fieldSquare(z, a *u256.Uint) {
	fieldMul(z, a, a)
}

func fieldMulEight(z, a *u256.Uint) {
	fieldDouble(z, a)
	fieldDouble(z, z)
	fieldDouble(z, z)
}

// uintBytes32 serializes a Uint as a fixed-width big-endian scalar, as required
// by crypto/modexp. The returned array is private to the call site.
func uintBytes32(value *u256.Uint) [32]byte {
	var result [32]byte
	for i := 0; i < 32; i++ {
		result[31-i] = byte(value[i/8] >> uint((i%8)*8))
	}
	return result
}

// modularExponentiation adapts the public, bounded 32-byte operands to the
// VM's crypto/modexp native. It returns false if the native refuses an operand.
func modularExponentiation(z, base, exponent, modulus *u256.Uint) bool {
	baseBytes := uintBytes32(base)
	exponentBytes := uintBytes32(exponent)
	modulusBytes := uintBytes32(modulus)
	result := modexp.ModExp(baseBytes[:], exponentBytes[:], modulusBytes[:])
	if len(result) != 32 {
		return false
	}
	z.SetBytes(result)
	return true
}

func pointFromAffine(x, y *u256.Uint) point {
	var result point
	result.x.Set(x)
	result.y.Set(y)
	result.z.SetOne()
	return result
}

func pointIsInfinity(value *point) bool {
	return value.z.IsZero()
}

// pointDouble uses the a=0 Jacobian doubling formula. All intermediates are
// reduced modulo p; the input is not overwritten until every output coordinate
// has been computed, so out may be the same point as value.
func pointDouble(out, value *point) {
	if pointIsInfinity(value) || value.y.IsZero() {
		*out = point{}
		return
	}

	var a, b, c, d, e, f, temp u256.Uint
	var x3, y3, z3 u256.Uint

	// A=X^2, B=Y^2, C=B^2, D=2*((X+B)^2-A-C), E=3*A, F=E^2.
	fieldSquare(&a, &value.x)
	fieldSquare(&b, &value.y)
	fieldSquare(&c, &b)
	fieldAdd(&temp, &value.x, &b)
	fieldSquare(&d, &temp)
	fieldSub(&d, &d, &a)
	fieldSub(&d, &d, &c)
	fieldDouble(&d, &d)
	fieldTriple(&e, &a)
	fieldSquare(&f, &e)

	fieldDouble(&temp, &d)
	fieldSub(&x3, &f, &temp)
	fieldSub(&temp, &d, &x3)
	fieldMul(&y3, &e, &temp)
	fieldMulEight(&temp, &c)
	fieldSub(&y3, &y3, &temp)
	fieldMul(&temp, &value.y, &value.z)
	fieldDouble(&z3, &temp)

	out.x = x3
	out.y = y3
	out.z = z3
}

// pointAddAffine adds the affine point b to Jacobian point a. It handles both
// exceptional cases (equal points and inverse points) explicitly. The mixed
// formula avoids a second input-point inversion and permits a fixed-size affine
// table in the joint scalar multiplication.
func pointAddAffine(out, a, b *point) {
	if pointIsInfinity(a) {
		*out = *b
		return
	}

	var z1Squared, u2, s2, h, rr, hh, hCubed, v, temp u256.Uint
	var x3, y3, z3 u256.Uint

	fieldSquare(&z1Squared, &a.z)
	fieldMul(&u2, &b.x, &z1Squared)
	fieldMul(&s2, &b.y, &a.z)
	fieldMul(&s2, &s2, &z1Squared)
	fieldSub(&h, &u2, &a.x)
	fieldSub(&rr, &s2, &a.y)
	if h.IsZero() {
		if rr.IsZero() {
			pointDouble(out, a)
		} else {
			*out = point{}
		}
		return
	}

	// H=U2-X1, r=S2-Y1, HH=H^2, H^3=H*HH, V=X1*HH.
	fieldSquare(&hh, &h)
	fieldMul(&hCubed, &h, &hh)
	fieldMul(&v, &a.x, &hh)
	fieldSquare(&x3, &rr)
	fieldSub(&x3, &x3, &hCubed)
	fieldDouble(&temp, &v)
	fieldSub(&x3, &x3, &temp)
	fieldSub(&temp, &v, &x3)
	fieldMul(&y3, &rr, &temp)
	fieldMul(&temp, &a.y, &hCubed)
	fieldSub(&y3, &y3, &temp)
	fieldMul(&z3, &a.z, &h)

	out.x = x3
	out.y = y3
	out.z = z3
}

// affineTable converts the non-infinity entries of two 16-point tables from
// Jacobian coordinates using Montgomery's batch-inversion trick. One modexp
// inversion replaces 30 separate inversions; all entry Z coordinates are
// nonzero because each table contains only the first 15 multiples of a
// non-infinity point in the prime-order secp256k1 group.
func affineTable(gTable, qTable *[16]point) bool {
	var prefix [30]u256.Uint
	var product u256.Uint
	product.SetOne()
	for i := 0; i < 30; i++ {
		var current *point
		if i < 15 {
			current = &gTable[i+1]
		} else {
			current = &qTable[i-14]
		}
		prefix[i] = product
		fieldMul(&product, &product, &current.z)
	}

	var productInverse u256.Uint
	if !modularExponentiation(&productInverse, &product, &fieldInverseExponent, &fieldPrime) {
		return false
	}
	for i := 29; i >= 0; i-- {
		var current *point
		if i < 15 {
			current = &gTable[i+1]
		} else {
			current = &qTable[i-14]
		}

		var zInverse, zInverseSquared, zInverseCubed u256.Uint
		fieldMul(&zInverse, &productInverse, &prefix[i])
		fieldMul(&productInverse, &productInverse, &current.z)
		fieldSquare(&zInverseSquared, &zInverse)
		fieldMul(&zInverseCubed, &zInverseSquared, &zInverse)
		fieldMul(&current.x, &current.x, &zInverseSquared)
		fieldMul(&current.y, &current.y, &zInverseCubed)
		current.z.SetOne()
	}
	return true
}

// jointMultiples builds affine 4-bit tables for G and Q. The fixed-window
// verifier then performs exactly 256 doublings and at most 128 mixed additions;
// the window count is independent of input values.
func jointMultiples(public *point, gTable, qTable *[16]point) bool {
	gTable[1] = generatorPoint()
	qTable[1] = *public
	for i := 2; i < 16; i++ {
		pointAddAffine(&gTable[i], &gTable[i-1], &gTable[1])
		pointAddAffine(&qTable[i], &qTable[i-1], &qTable[1])
	}
	return affineTable(gTable, qTable)
}

func scalarNibble(value *u256.Uint, index int) uint {
	limb := index / 16
	shift := uint((index % 16) * 4)
	return uint((value[limb] >> shift) & 0x0f)
}
