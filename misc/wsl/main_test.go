package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestGnoWhitespace(t *testing.T) {
	tests := []struct {
		name   string
		source string
		issue  string
	}{
		{
			name: "related assignment and condition",
			source: `package keeper
func check(cur realm) {
    order, err := getOrder(cross(cur))
    if err != nil {
        panic(err.Error())
    }

    assertIsOrderOwner(order, cur.Previous().Address())
}
`,
		},
		{
			name: "unrelated assignment before condition",
			source: `package keeper
func check(cur realm) {
    order := getOrder(cross(cur))
    if closed {
        panic("closed")
    }
}
`,
			issue: "above if",
		},
		{
			name: "return after multiple statements",
			source: `package keeper
func check(cur realm) address {
    assertCaller(cur)
    assertOpen()
    return cur.Previous().Address()
}
`,
			issue: "above return",
		},
		{
			name:   "raw string contents are not statements",
			source: "package keeper\nfunc message() string {\n    return `\nif closed {\nreturn\n}\n`\n}\n",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, issues, err := diagnostics("fixture.gno", []byte(tt.source))
			if err != nil {
				t.Fatal(err)
			}
			if tt.issue == "" {
				if len(issues) != 0 {
					t.Fatalf("unexpected diagnostics: %v", issues)
				}
				return
			}
			for _, issue := range issues {
				if strings.Contains(issue.Message, tt.issue) {
					return
				}
			}
			t.Fatalf("missing diagnostic %q: %v", tt.issue, issues)
		})
	}
}

func TestFixPreservesGnoSource(t *testing.T) {
	path := filepath.Join(t.TempDir(), "keeper.gno")
	source := "package keeper\nfunc check(cur realm) address {\n\tassertCaller(cur)\n\tassertOpen()\n\treturn cur.Previous().Address()\n}\n"
	if err := os.WriteFile(path, []byte(source), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := checkFile(path, true); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	want := strings.Replace(source, "\treturn", "\n\treturn", 1)
	if string(got) != want {
		t.Fatalf("fix changed more than whitespace:\ngot: %q\nwant: %q", got, want)
	}
	if err := checkFile(path, false); err != nil {
		t.Fatal(err)
	}
}

func TestMalformedGnoFails(t *testing.T) {
	_, _, err := diagnostics("broken.gno", []byte("package keeper\nfunc broken( {"))
	if err == nil {
		t.Fatal("malformed source must fail instead of being skipped")
	}
}
