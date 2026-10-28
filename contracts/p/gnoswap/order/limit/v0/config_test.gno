package limit

import (
	"errors"
	"testing"
)

func TestConfigSetProtocolFeeRate(t *testing.T) {
	tests := []struct {
		name                string
		protocolFeeRate     int64
		wantProtocolFeeRate int64
		wantError           error
	}{
		{name: "zero", protocolFeeRate: 0, wantProtocolFeeRate: 0},
		{name: "typical", protocolFeeRate: 30, wantProtocolFeeRate: 30},
		{name: "maximum", protocolFeeRate: MaxProtocolFeeRate, wantProtocolFeeRate: MaxProtocolFeeRate},
		{name: "negative preserves previous rate", protocolFeeRate: -1, wantProtocolFeeRate: 15, wantError: ErrInvalidProtocolFeeRate},
		{name: "above maximum preserves previous rate", protocolFeeRate: MaxProtocolFeeRate + 1, wantProtocolFeeRate: 15, wantError: ErrInvalidProtocolFeeRate},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			config := NewConfig(15, 1, 2, 3)

			err := config.SetProtocolFeeRate(tt.protocolFeeRate)
			if tt.wantError != nil {
				if !errors.Is(err, tt.wantError) {
					t.Fatalf("SetProtocolFeeRate(%d) error = %v, want %v", tt.protocolFeeRate, err, tt.wantError)
				}
			} else if err != nil {
				t.Fatalf("SetProtocolFeeRate(%d) error = %v", tt.protocolFeeRate, err)
			}

			if config.ProtocolFeeRate() != tt.wantProtocolFeeRate {
				t.Fatalf("ProtocolFeeRate() = %d, want %d", config.ProtocolFeeRate(), tt.wantProtocolFeeRate)
			}
		})
	}
}
