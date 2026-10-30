package harness

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestAbortsRejectsEmptyExpectationBeforeCallingAction(cur realm, t *testing.T) {
	called := false

	uassert.PanicsWithMessage(t, cur, "harness: Aborts requires a non-empty expected rejection message", func() {
		Aborts(0, cur, "", func() { called = true })
	})
	uassert.False(t, called, "an empty expectation must fail before executing the action")
}
