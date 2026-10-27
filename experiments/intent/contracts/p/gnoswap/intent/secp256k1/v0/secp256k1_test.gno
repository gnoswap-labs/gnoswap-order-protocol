package secp256k1_test

import (
	"encoding/hex"
	"testing"

	secp "gno.land/p/gnoswap/intent/secp256k1/v0"
)

func decodeFixture(t *testing.T, value string) []byte {
	decoded, err := hex.DecodeString(value)
	if err != nil {
		t.Fatal(err)
	}
	return decoded
}

func cloneFixture(value []byte) []byte {
	cloned := make([]byte, len(value))
	copy(cloned, value)
	return cloned
}

// These fixed values were produced by the repository's native
// PrivKeySecp256k1.PubKey and PrivKeySecp256k1.Sign implementations from the
// upstream secp256k1 test private key. Sign hashes the message once with SHA-256.
func TestVerifyNativeSignerFixture(t *testing.T) {
	publicKey := decodeFixture(t, "02950e1cdfcb133d6024109fd489f734eeb4502418e538c28481f22bce276f248c")
	message := []byte("gno pure secp256k1 verifier fixture")
	signature := decodeFixture(t, "0bc47f65776767415c32f9dcf356cf11a7df6f888410af4c0ab5ab7d958fc0967a10a387cfdc1175022d820e2dac7e05602364430a150434bf41d9d1a128627a")
	if !secp.Verify(publicKey, message, signature) {
		t.Fatal("native signer fixture did not verify")
	}
}

// Native signer vector with an odd compressed public key and empty message.
// This exercises selection of the other square root during decompression.
func TestVerifyOddCompressedPublicKey(t *testing.T) {
	publicKey := decodeFixture(t, "03cde5a053bce0636450a687662f4ae29ad426a9776ca19f11fe0317e9efe4946f")
	signature := decodeFixture(t, "7cc402f1abda1f7ce1e437df8a1b9cac770669ffbbfac8f98c0660285ef5615d5b3014ed113b8436e25743058743dd684f8ade98f3848e6be2a6c4870cdb8daf")
	if !secp.Verify(publicKey, nil, signature) {
		t.Fatal("odd-parity native signer fixture did not verify")
	}
}

func TestVerifyRejectsMalformedAndTamperedInputs(t *testing.T) {
	publicKey := decodeFixture(t, "02950e1cdfcb133d6024109fd489f734eeb4502418e538c28481f22bce276f248c")
	message := []byte("gno pure secp256k1 verifier fixture")
	signature := decodeFixture(t, "0bc47f65776767415c32f9dcf356cf11a7df6f888410af4c0ab5ab7d958fc0967a10a387cfdc1175022d820e2dac7e05602364430a150434bf41d9d1a128627a")

	tamperedMessage := cloneFixture(message)
	tamperedMessage[0] ^= 1
	tamperedSignature := cloneFixture(signature)
	tamperedSignature[3] ^= 1

	zeroR := cloneFixture(signature)
	zeroS := cloneFixture(signature)
	for i := 0; i < 32; i++ {
		zeroR[i] = 0
		zeroS[32+i] = 0
	}

	rAtOrder := decodeFixture(t, "fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd03641417a10a387cfdc1175022d820e2dac7e05602364430a150434bf41d9d1a128627a")
	sAtOrder := decodeFixture(t, "0bc47f65776767415c32f9dcf356cf11a7df6f888410af4c0ab5ab7d958fc096fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141")
	highS := decodeFixture(t, "0bc47f65776767415c32f9dcf356cf11a7df6f888410af4c0ab5ab7d958fc09685ef5c783023ee8afdd27df1d25381f95a8b78a3a5339c07009084bb2f0ddec7")

	badPrefix := cloneFixture(publicKey)
	badPrefix[0] = 0x04
	offCurve := make([]byte, 33) // x=0 gives y^2=7, a quadratic non-residue.
	offCurve[0] = 0x02
	outOfRangeX := decodeFixture(t, "02fffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2f")

	shortSignature := signature[:63]
	longSignature := append(cloneFixture(signature), 0)
	shortPublicKey := publicKey[:32]
	longPublicKey := append(cloneFixture(publicKey), 0)

	cases := []struct {
		name      string
		publicKey []byte
		message   []byte
		signature []byte
	}{
		{"changed message", publicKey, tamperedMessage, signature},
		{"changed signature", publicKey, message, tamperedSignature},
		{"empty public key", nil, message, signature},
		{"short public key", shortPublicKey, message, signature},
		{"long public key", longPublicKey, message, signature},
		{"invalid compressed-key prefix", badPrefix, message, signature},
		{"off-curve public key", offCurve, message, signature},
		{"x outside field", outOfRangeX, message, signature},
		{"short signature", publicKey, message, shortSignature},
		{"long signature", publicKey, message, longSignature},
		{"zero r", publicKey, message, zeroR},
		{"zero s", publicKey, message, zeroS},
		{"r equals group order", publicKey, message, rAtOrder},
		{"s equals group order", publicKey, message, sAtOrder},
		{"high s", publicKey, message, highS},
	}
	for _, tc := range cases {
		if secp.Verify(tc.publicKey, tc.message, tc.signature) {
			t.Errorf("Verify accepted %s", tc.name)
		}
	}
}
