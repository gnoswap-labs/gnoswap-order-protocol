package manager

import (
	"testing"

	uassert "gno.land/p/nt/uassert/v0"
)

func TestDelayGet(t *testing.T) {
	scheduled := Delay{effectDate: 100, valueBefore: 5, valueAfter: 50}

	tests := []struct {
		name     string
		delay    Delay
		at       TimePoint
		expected uint32
	}{
		{name: "new delay is active", delay: NewDelay(7), at: 1, expected: 7},
		{name: "before the effect date", delay: scheduled, at: 99, expected: 5},
		{name: "at the effect date", delay: scheduled, at: 100, expected: 50},
		{name: "after the effect date", delay: scheduled, at: 101, expected: 50},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			uassert.Equal(t, tt.expected, tt.delay.Get(tt.at))
		})
	}
}

func TestDelayWithUpdate(t *testing.T) {
	tests := []struct {
		name           string
		current        uint32
		newDelay       uint32
		minSetback     uint32
		expectedEffect TimePoint
	}{
		{name: "increase waits the min setback", current: 10, newDelay: 100, minSetback: 50, expectedEffect: 1_050},
		{name: "small decrease waits the min setback", current: 100, newDelay: 80, minSetback: 50, expectedEffect: 1_050},
		{name: "large decrease waits the difference", current: 500, newDelay: 100, minSetback: 50, expectedEffect: 1_400},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			updated, effect := NewDelay(tt.current).WithUpdate(1_000, tt.newDelay, tt.minSetback)

			uassert.Equal(t, tt.expectedEffect.Int64(), effect.Int64())
			uassert.Equal(t, tt.current, updated.Get(effect-1))
			uassert.Equal(t, tt.newDelay, updated.Get(effect))
		})
	}
}
