package impl

import (
	"strings"
	"testing"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

var (
	testMalloryAddr = testutils.TestAddress("mallory")
	testFooPath     = "gno.land/r/onbloc/foo.FOO"
	testBarPath     = "gno.land/r/onbloc/bar.BAR"
)

func TestDefaultConfig(cur realm, t *testing.T) {
	tests := []struct {
		name     string
		expected string
	}{
		{name: "min amount per execution", expected: `"minAmountPerExecution":"1"`},
		{name: "max total executions", expected: `"maxTotalExecutions":"10000"`},
		{name: "max settle batch", expected: `"maxSettleBatch":"50"`},
		{name: "allowed intervals", expected: `"allowedIntervals":["60","3600","86400","604800","2592000"]`},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(cur realm, t *testing.T) {
			config := newTestDCAOrder(cur).GetConfigJSON()

			uassert.True(t, strings.Contains(config, tt.expected), config)
		})
	}
}
