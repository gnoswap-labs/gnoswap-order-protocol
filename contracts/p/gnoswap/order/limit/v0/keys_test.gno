package limit

import "testing"

func TestOrderKeysSortByNumericID(t *testing.T) {
	ids := []uint64{0, 1, 9, 10, 255, 256, ^uint64(0) - 1, ^uint64(0)}

	for i := 1; i < len(ids); i++ {
		lower, higher := OrderKey(ids[i-1]), OrderKey(ids[i])
		if lower >= higher {
			t.Fatalf("OrderKey(%d) = %q is not before OrderKey(%d) = %q", ids[i-1], lower, ids[i], higher)
		}
	}
}

func TestOwnerOrderKeyPrefixBoundaries(t *testing.T) {
	owner := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	otherOwner := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gj")
	prefix := OwnerOrderPrefix(owner)
	end := PrefixEnd(prefix)

	ids := []uint64{0, 1, 1 << 32, ^uint64(0)}
	for _, id := range ids {
		key := OwnerOrderKey(owner, id)
		if key < prefix || key >= end {
			t.Fatalf("owner key for ID %d is outside [%q, %q)", id, prefix, end)
		}
	}

	otherOwnerKey := OwnerOrderKey(otherOwner, 1)
	if otherOwnerKey >= prefix && otherOwnerKey < end {
		t.Fatalf("other owner's key %q fell inside owner prefix range [%q, %q)", otherOwnerKey, prefix, end)
	}
}
