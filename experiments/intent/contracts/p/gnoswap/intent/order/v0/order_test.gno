package order_test

import (
	"bytes"
	"testing"

	order "gno.land/p/gnoswap/intent/order/v0"
)

func TestPartialFillPriceFloor(t *testing.T) {
	cases := []struct {
		total, minimum, fill, want int64
	}{
		{1000, 901, 400, 361},
		{1000, 901, 600, 541},
		{1000, 901, 1000, 901},
		{3, 2, 1, 1},
		{9223372036854775807, 9223372036854775807, 9223372036854775806, 9223372036854775806},
	}
	for _, tc := range cases {
		got, err := order.MinimumOutput(tc.total, tc.minimum, tc.fill)
		if err != nil || got != tc.want {
			t.Fatalf("minimum(%d,%d,%d) = %d, %v; want %d", tc.total, tc.minimum, tc.fill, got, err, tc.want)
		}
	}
	for _, fill := range []int64{-1, 0, 1001} {
		if _, err := order.MinimumOutput(1000, 901, fill); err == nil {
			t.Fatalf("invalid fill %d accepted", fill)
		}
	}
}

func TestSigningDomainAndFieldBoundaries(t *testing.T) {
	owner := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	recipient := address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")
	first := order.SigningBytes("chain-A", "realm-A", owner, recipient, "A:B", "C", 100, 200, 7, 2000000000)
	variants := [][]byte{
		order.SigningBytes("chain-B", "realm-A", owner, recipient, "A:B", "C", 100, 200, 7, 2000000000),
		order.SigningBytes("chain-A", "realm-B", owner, recipient, "A:B", "C", 100, 200, 7, 2000000000),
		order.SigningBytes("chain-A", "realm-A", owner, recipient, "A", "B:C", 100, 200, 7, 2000000000),
		order.SigningBytes("chain-A", "realm-A", recipient, owner, "A:B", "C", 100, 200, 7, 2000000000),
		order.SigningBytes("chain-A", "realm-A", owner, recipient, "A:B", "C", 100, 200, 8, 2000000000),
	}
	for _, changed := range variants {
		if bytes.Equal(first, changed) {
			t.Fatal("different signed domain or fields share a signing message")
		}
	}
}
