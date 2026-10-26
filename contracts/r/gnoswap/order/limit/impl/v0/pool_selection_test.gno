package impl

import "testing"

func TestRecordPoolQuoteRequiresFullInputAndPositiveOutput(t *testing.T) {
	tests := []struct {
		name       string
		input      string
		output     string
		wantQuoted bool
		wantOut    int64
	}{
		{name: "partial input", input: "99", output: "10"},
		{name: "zero output", input: "100", output: "0"},
		{name: "invalid input", input: "not-an-amount", output: "10"},
		{name: "invalid output", input: "100", output: "not-an-amount"},
		{name: "full positive quote", input: "100", output: "10", wantQuoted: true, wantOut: 10},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			candidate := &poolCandidate{fee: 500}
			if recordPoolQuote(candidate, 100, tt.input, tt.output) != tt.wantQuoted {
				t.Fatalf("recordPoolQuote() quoted = %t, want %t", candidate.quoted, tt.wantQuoted)
			}
			if candidate.quoted != tt.wantQuoted || candidate.quoteOut != tt.wantOut {
				t.Fatalf("candidate quote = (%t, %d), want (%t, %d)", candidate.quoted, candidate.quoteOut, tt.wantQuoted, tt.wantOut)
			}
		})
	}
}

func TestBestQuotedPoolRanksByOutputThenLowerFee(t *testing.T) {
	candidates := []*poolCandidate{
		{poolPath: "fee-300", fee: 300, quoted: true, quoteOut: 100},
		{poolPath: "fee-100", fee: 100, quoted: true, quoteOut: 100},
		{poolPath: "fee-50", fee: 50, quoted: true, quoteOut: 99},
		{poolPath: "unquoted", fee: 1, quoteOut: 1_000},
		{poolPath: "zero", fee: 200, quoted: true},
	}

	selected := bestQuotedPool(candidates)
	if selected == nil || selected.poolPath != "fee-100" {
		if selected == nil {
			t.Fatal("bestQuotedPool() = nil, want fee-100")
		}
		t.Fatalf("bestQuotedPool() = %s, want fee-100", selected.poolPath)
	}
}

func TestBestQuotedPoolReturnsNilWithoutUsableQuote(t *testing.T) {
	candidates := []*poolCandidate{
		{poolPath: "unquoted", fee: 100, quoteOut: 10},
		{poolPath: "zero", fee: 500, quoted: true},
	}

	if selected := bestQuotedPool(candidates); selected != nil {
		t.Fatalf("bestQuotedPool() = %s, want nil", selected.poolPath)
	}
}
