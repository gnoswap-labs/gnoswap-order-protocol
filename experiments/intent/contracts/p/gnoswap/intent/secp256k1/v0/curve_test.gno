package secp256k1

import (
	"encoding/hex"
	"testing"

	u256 "gno.land/p/gnoswap/uint256/v1"
)

func fieldVectorValue(t *testing.T, encoded string) u256.Uint {
	data, err := hex.DecodeString(encoded)
	if err != nil {
		t.Fatal(err)
	}
	var value u256.Uint
	value.SetBytes(data)
	return value
}

// The expected residues are fixed big-endian vectors, calculated independently
// of the pseudo-Mersenne fold. Inputs are all canonical field elements.
func TestFieldMulLiteralVectors(t *testing.T) {
	cases := []struct {
		name string
		x    string
		y    string
		want string
	}{
		{
			name: "zero",
			x:    "0000000000000000000000000000000000000000000000000000000000000000",
			y:    "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2E",
			want: "0000000000000000000000000000000000000000000000000000000000000000",
		},
		{
			name: "one times p minus one",
			x:    "0000000000000000000000000000000000000000000000000000000000000001",
			y:    "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2E",
			want: "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2E",
		},
		{
			name: "p minus one squared",
			x:    "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2E",
			y:    "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2E",
			want: "0000000000000000000000000000000000000000000000000000000000000001",
		},
		{
			name: "p minus two times p minus three",
			x:    "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2D",
			y:    "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2C",
			want: "0000000000000000000000000000000000000000000000000000000000000006",
		},
		{
			name: "generator x times y",
			x:    "79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798",
			y:    "483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8",
			want: "FD3DC529C6EB60FB9D166034CF3C1A5A72324AA9DFD3428A56D7E1CE0179FD9B",
		},
		{
			name: "p minus one times generator x",
			x:    "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2E",
			y:    "79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798",
			want: "8641998106234453AA5F9D6A3178F4F8FD640324D231D726A60D7EA3E907E497",
		},
		{
			name: "wide limb pattern",
			x:    "D5A4C3B2E1F08796D5A4C3B2E1F08796D5A4C3B2E1F08796D5A4C3B2E1F08796",
			y:    "C3D2E1F08796A5B4C3D2E1F08796A5B4C3D2E1F08796A5B4C3D2E1F08796A5B4",
			want: "686C7BAC251B1BB14DB41961140F763032FBB7160303D0AFBBAFD870FB5287D2",
		},
	}

	for _, tc := range cases {
		x := fieldVectorValue(t, tc.x)
		y := fieldVectorValue(t, tc.y)
		want := fieldVectorValue(t, tc.want)
		var got u256.Uint
		fieldMul(&got, &x, &y)
		if !got.Eq(&want) {
			t.Errorf("%s: fieldMul mismatch", tc.name)
		}
	}

	// Verify that the destination may safely alias either source operand.
	aliasX := fieldVectorValue(t, "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2E")
	aliasY := fieldVectorValue(t, "79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798")
	aliasWant := fieldVectorValue(t, "8641998106234453AA5F9D6A3178F4F8FD640324D231D726A60D7EA3E907E497")
	fieldMul(&aliasX, &aliasX, &aliasY)
	if !aliasX.Eq(&aliasWant) {
		t.Errorf("aliased destination: fieldMul mismatch")
	}
}
