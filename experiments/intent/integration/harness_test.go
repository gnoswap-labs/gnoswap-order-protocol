package integration

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"

	"github.com/gnolang/gno/gno.land/pkg/keyscli"
	gno_integration "github.com/gnolang/gno/gnovm/pkg/integration"
	"github.com/gnolang/gno/tm2/pkg/commands"
	"github.com/gnolang/gno/tm2/pkg/crypto"
	"github.com/gnolang/gno/tm2/pkg/crypto/keys"
	"github.com/gnolang/gno/tm2/pkg/crypto/keys/client"
	"github.com/rogpeppe/go-internal/testscript"
)

const (
	intentSettlementPath = "gno.land/r/gnoswap/intent/settlement"
	intentRouterAddress  = "g1vc883gshu5z7ytk5cdynhc8c2dh67pdp4cszkp"
)

type intentStateKey struct{}

type intentFill struct {
	owner     string
	recipient string
	filler    string
	nonce     uint64
	input     int64
	output    int64
	filled    int64
	route     string
	quote     string
}

type intentScriptState struct {
	lastFill       *intentFill
	lastFailure    string
	totalInput     int64
	totalOutput    int64
	filledInputs   map[string]int64
	intentTxCount  int
	intentGasMax   int64
	intentGasTotal int64
}

type intentEvent struct {
	Type  string `json:"type"`
	Attrs []struct {
		Key   string `json:"key"`
		Value string `json:"value"`
	} `json:"attrs"`
}

func TestIntentPresignIntegration(t *testing.T) {
	t.Parallel()

	gnoDir := os.Getenv("GNO_DIR")
	gnoswapDir := os.Getenv("GNOSWAP_DIR")
	testdataDir := os.Getenv("INTENT_TESTDATA_DIR")
	if gnoDir == "" || gnoswapDir == "" || testdataDir == "" {
		t.Fatal("GNO_DIR, GNOSWAP_DIR, and INTENT_TESTDATA_DIR must be set by experiments/intent/run.sh")
	}

	examplesDir, err := makeIntentExamplesOverlay(t, gnoDir, gnoswapDir)
	if err != nil {
		t.Fatal(err)
	}

	p := gno_integration.NewTestingParams(t, testdataDir)
	originalSetup := p.Setup
	p.Setup = func(env *testscript.Env) error {
		if originalSetup != nil {
			if err := originalSetup(env); err != nil {
				return err
			}
		}
		gasWanted := os.Getenv("INTENT_GAS_WANTED")
		if gasWanted == "" {
			gasWanted = "3000000000"
		}
		env.Setenv("INTENT_GAS_WANTED", gasWanted)
		env.Setenv("INTENT_CONTRACT_DIR", os.Getenv("INTENT_CONTRACT_DIR"))
		env.Values[intentStateKey{}] = &intentScriptState{filledInputs: make(map[string]int64)}
		return nil
	}

	if err := SetupGnolandTestscript(t, &p); err != nil {
		t.Fatal(err)
	}
	p.Cmds["loadpkg"] = intentLoadPackageCmd(examplesDir)
	p.Cmds["scanf"] = intentLoadPackageCmd(examplesDir)
	p.Cmds["presign"] = intentPresignCmd
	p.Cmds["qeval-set"] = intentQevalSetCmd(t.Context())
	p.Cmds["intent-check-fill"] = intentCheckFillCmd(t.Context())
	p.Cmds["intent-check-untouched"] = intentCheckUntouchedCmd(t.Context())
	p.Cmds["intent-check-rollback"] = intentCheckRollbackCmd(t.Context())
	p.Cmds["intent-gas-summary"] = intentGasSummaryCmd
	p.Cmds["gnokey"] = intentGnokeyCmd(t.Context())

	testscript.Run(t, p)
}

// makeIntentExamplesOverlay adds the checked-out Router modules to a private
// examples tree. The source checkouts remain read-only; the in-memory node's
// loader sees a union of Gno's base examples and the Router contract tree.
func makeIntentExamplesOverlay(t *testing.T, gnoDir, gnoswapDir string) (string, error) {
	t.Helper()

	root := t.TempDir()
	examples := filepath.Join(root, "examples")
	base := filepath.Join(gnoDir, "examples", "gno.land")
	pBase := filepath.Join(base, "p")
	rBase := filepath.Join(base, "r")
	pOverlay := filepath.Join(examples, "gno.land", "p")
	rOverlay := filepath.Join(examples, "gno.land", "r")

	if err := os.MkdirAll(pOverlay, 0o755); err != nil {
		return "", err
	}
	if err := os.MkdirAll(rOverlay, 0o755); err != nil {
		return "", err
	}
	if err := linkChildren(pBase, pOverlay, map[string]bool{"gnoswap": true}); err != nil {
		return "", err
	}
	if err := linkChildren(rBase, rOverlay, map[string]bool{"gnoswap": true, "onbloc": true}); err != nil {
		return "", err
	}

	contract := filepath.Join(gnoswapDir, "contract")
	if err := linkPath(filepath.Join(contract, "p", "gnoswap"), filepath.Join(pOverlay, "gnoswap")); err != nil {
		return "", err
	}
	if err := linkPath(filepath.Join(contract, "r", "gnoswap"), filepath.Join(rOverlay, "gnoswap")); err != nil {
		return "", err
	}

	onblocOverlay := filepath.Join(rOverlay, "onbloc")
	if err := os.MkdirAll(onblocOverlay, 0o755); err != nil {
		return "", err
	}
	if err := linkChildren(filepath.Join(rBase, "onbloc"), onblocOverlay, map[string]bool{
		"foo": true, "bar": true, "baz": true, "qux": true, "obl": true,
	}); err != nil && !os.IsNotExist(err) {
		return "", err
	}
	for _, name := range []string{"foo", "bar", "baz", "qux", "obl"} {
		source := filepath.Join(contract, "r", "gnoswap", "test_token", name)
		if err := linkPath(source, filepath.Join(onblocOverlay, name)); err != nil {
			return "", err
		}
	}

	quarantined := filepath.Join(gnoDir, "examples", "quarantined")
	if _, err := os.Stat(quarantined); err == nil {
		if err := linkPath(quarantined, filepath.Join(examples, "quarantined")); err != nil {
			return "", err
		}
	}
	return examples, nil
}

func linkChildren(source, destination string, excluded map[string]bool) error {
	entries, err := os.ReadDir(source)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if excluded[entry.Name()] {
			continue
		}
		if err := linkPath(filepath.Join(source, entry.Name()), filepath.Join(destination, entry.Name())); err != nil {
			return err
		}
	}
	return nil
}

// The node's package loader includes test imports in its dependency graph.
// Mirror source-only modules, as the repository setup runner does, to avoid
// production packages acquiring their test fixtures' reverse dependencies.
func linkPath(source, destination string) error {
	absolute, err := filepath.Abs(source)
	if err != nil {
		return err
	}
	info, err := os.Stat(absolute)
	if err != nil {
		return fmt.Errorf("required integration source %q: %w", absolute, err)
	}
	if info.IsDir() {
		if err := os.MkdirAll(destination, 0o755); err != nil {
			return err
		}
		return linkChildren(absolute, destination, nil)
	}
	name := info.Name()
	if strings.HasSuffix(name, "_test.gno") || strings.HasSuffix(name, "_filetest.gno") {
		return nil
	}
	if name != "gnomod.toml" && !strings.HasSuffix(name, ".gno") {
		return nil
	}
	if err := os.Symlink(absolute, destination); err != nil {
		return fmt.Errorf("link %q to %q: %w", destination, absolute, err)
	}
	return nil
}

func intentLoadPackageCmd(examplesDir string) func(*testscript.TestScript, bool, []string) {
	return func(ts *testscript.TestScript, neg bool, args []string) {
		args, err := unquote(args)
		if err != nil {
			tsValidateError(ts, "loadpkg", neg, err)
			return
		}
		if len(args) == 0 || len(args) > 2 {
			ts.Fatalf("loadpkg expects <gno-path> [source-dir]")
		}

		pkgs := ts.Value(envKeyPkgsLoader).(*PkgsLoader)
		path := ""
		dir := args[0]
		if len(args) == 2 {
			path = args[0]
			dir = filepath.Clean(args[1])
		}
		if dir == "all" {
			if err := pkgs.LoadAllPackagesFromDir(examplesDir); err != nil {
				ts.Fatalf("unable to load packages from %q: %s", examplesDir, err)
			}
			return
		}
		if !filepath.IsAbs(dir) && !strings.HasPrefix(dir, ts.Getenv("WORK")) {
			dir = ResolveExamplePath(examplesDir, dir)
		}
		if err := pkgs.LoadPackage(examplesDir, dir, path); err != nil {
			ts.Fatalf("loadpkg unable to load %q: %s", args[0], err)
		}
	}
}

func intentPresignCmd(ts *testscript.TestScript, neg bool, args []string) {
	if neg {
		ts.Fatalf("presign does not support negation")
	}
	args, err := unquote(args)
	if err != nil {
		ts.Fatalf("presign arguments: %s", err)
	}
	if len(args) != 12 && len(args) != 13 {
		ts.Fatalf("presign expects <key> <prefix> <chain-id> <settlement-path> <owner> <recipient> <token-in> <token-out> <amount-in> <min-out> <nonce> <expires-at> [tamper]")
	}

	amountIn, err := strconv.ParseInt(args[8], 10, 64)
	if err != nil {
		ts.Fatalf("invalid amount-in: %s", err)
	}
	minOut, err := strconv.ParseInt(args[9], 10, 64)
	if err != nil {
		ts.Fatalf("invalid min-out: %s", err)
	}
	nonce, err := strconv.ParseUint(args[10], 10, 64)
	if err != nil {
		ts.Fatalf("invalid nonce: %s", err)
	}
	expiresAt, err := strconv.ParseInt(args[11], 10, 64)
	if err != nil {
		ts.Fatalf("invalid expiry: %s", err)
	}

	kb, err := keys.NewKeyBaseFromDir(ts.Getenv("GNOHOME"))
	if err != nil {
		ts.Fatalf("open temporary native keybase: %s", err)
	}
	message := intentSigningBytes(args[2], args[3], args[4], args[5], args[6], args[7], amountIn, minOut, nonce, expiresAt)
	signature, pub, err := kb.Sign(args[0], "", message)
	if err != nil {
		ts.Fatalf("sign order with temporary native key: %s", err)
	}
	if len(args) == 13 && args[12] == "tamper" {
		last := len(signature) - 1
		if signature[last] == 0 {
			signature[last] = 1
		} else {
			signature[last] = 0
		}
	}
	prefix := args[1]
	ts.Setenv(prefix+"_PUBKEY", crypto.PubKeyToBech32(pub))
	ts.Setenv(prefix+"_SIGNATURE", hex.EncodeToString(signature))
}

func intentSigningBytes(chainID, settlementPath, owner, recipient, tokenIn, tokenOut string, amountIn, minOut int64, nonce uint64, expiresAt int64) []byte {
	fields := []string{
		"gnoswap-intent-v1", chainID, settlementPath, owner, recipient,
		tokenIn, tokenOut,
		strconv.FormatInt(amountIn, 10), strconv.FormatInt(minOut, 10),
		strconv.FormatUint(nonce, 10), strconv.FormatInt(expiresAt, 10),
	}
	var message []byte
	for _, field := range fields {
		message = append(message, strconv.Itoa(len(field))...)
		message = append(message, ':')
		message = append(message, field...)
		message = append(message, ',')
	}
	return message
}

func intentQevalSetCmd(ctx context.Context) func(*testscript.TestScript, bool, []string) {
	return func(ts *testscript.TestScript, neg bool, args []string) {
		if neg {
			ts.Fatalf("qeval-set does not support negation")
		}
		args, err := unquote(args)
		if err != nil || len(args) != 2 {
			ts.Fatalf("qeval-set expects <env-name> <expression>")
		}
		output, _, err := runIntentGnokey(ctx, ts, []string{"query", "vm/qeval", "--data", args[1]})
		if err != nil {
			ts.Fatalf("qeval-set: %s", err)
		}
		value, err := parseGnoString(output)
		if err != nil {
			ts.Fatalf("qeval-set result %q: %s", strings.TrimSpace(output), err)
		}
		ts.Setenv(args[0], value)
	}
}

func intentGnokeyCmd(ctx context.Context) func(*testscript.TestScript, bool, []string) {
	return func(ts *testscript.TestScript, neg bool, args []string) {
		args, err := unquote(args)
		if err != nil {
			tsValidateError(ts, "gnokey", neg, err)
			return
		}
		state := intentState(ts)
		intentExecution := isIntentExecution(args)
		if intentExecution {
			state.lastFill = nil
			state.lastFailure = ""
		}
		output, stderr, err := runIntentGnokey(ctx, ts, args)
		if intentExecution {
			// keyscli installs its own result callbacks. Observe the real CLI
			// receipt instead of registering callbacks that it overwrites.
			gasMatch := intentGasResult.FindStringSubmatch(output)
			eventsMatch := intentEventsResult.FindStringSubmatch(output)
			if len(gasMatch) != 2 || len(eventsMatch) != 2 {
				ts.Fatalf("Execute returned no gas/event receipt: %s", output)
			}
			gasUsed, parseErr := strconv.ParseInt(gasMatch[1], 10, 64)
			if parseErr != nil {
				ts.Fatalf("invalid Execute gas receipt: %s", parseErr)
			}
			state.intentTxCount++
			state.intentGasTotal += gasUsed
			state.intentGasMax = max(state.intentGasMax, gasUsed)
			state.lastFill = parseIntentFillEvent([]byte(eventsMatch[1]))
			if err != nil && state.lastFill != nil {
				ts.Fatalf("failed Execute emitted an IntentFilled event")
			}
		}
		fmt.Fprint(ts.Stdout(), output)
		fmt.Fprint(ts.Stderr(), stderr)
		if err != nil {
			state.lastFailure = err.Error()
		}
		tsValidateError(ts, "gnokey", neg, err)
	}
}

func runIntentGnokey(ctx context.Context, ts *testscript.TestScript, args []string) (string, string, error) {
	io := commands.NewTestIO()
	var stdout, stderr bytes.Buffer
	io.SetOut(commands.WriteNopCloser(&stdout))
	io.SetErr(commands.WriteNopCloser(&stderr))
	if stdin, ok := ts.Value(envKeyStdinBuffer).(*strings.Builder); ok && stdin.Len() > 0 {
		io.SetIn(strings.NewReader(stdin.String()))
		stdin.Reset()
	} else {
		io.SetIn(strings.NewReader("\n"))
	}

	cmd := keyscli.NewRootCmd(io, client.DefaultBaseOptions)

	defaultArgs := []string{
		"-home", ts.Getenv("GNOHOME"),
		"-insecure-password-stdin=true",
	}
	if rpcAddr := ts.Getenv("RPC_ADDR"); rpcAddr != "" {
		defaultArgs = append(defaultArgs, "-remote", rpcAddr)
	}
	if err := cmd.ParseAndRun(ctx, append(defaultArgs, args...)); err != nil {
		return stdout.String(), stderr.String(), err
	}
	return stdout.String(), stderr.String(), nil
}

func isIntentExecution(args []string) bool {
	pkgPath, function := "", ""
	for i := 0; i+1 < len(args); i++ {
		switch args[i] {
		case "-pkgpath":
			pkgPath = args[i+1]
		case "-func":
			function = args[i+1]
		}
	}
	return pkgPath == intentSettlementPath && function == "Execute"
}

func parseIntentFillEvent(encoded []byte) *intentFill {
	var events []intentEvent
	if err := json.Unmarshal(encoded, &events); err != nil {
		return nil
	}
	for _, event := range events {
		if event.Type != "IntentFilled" {
			continue
		}
		attrs := make(map[string]string, len(event.Attrs))
		for _, attr := range event.Attrs {
			attrs[attr.Key] = attr.Value
		}
		nonce, err := strconv.ParseUint(attrs["nonce"], 10, 64)
		if err != nil {
			return nil
		}
		input, err := strconv.ParseInt(attrs["input"], 10, 64)
		if err != nil {
			return nil
		}
		output, err := strconv.ParseInt(attrs["output"], 10, 64)
		if err != nil {
			return nil
		}
		filled, err := strconv.ParseInt(attrs["filledInput"], 10, 64)
		if err != nil {
			return nil
		}
		return &intentFill{
			owner: attrs["owner"], recipient: attrs["recipient"], filler: attrs["filler"],
			nonce: nonce, input: input, output: output, filled: filled,
			route: attrs["routeArr"], quote: attrs["quoteArr"],
		}
	}
	return nil
}

func intentCheckFillCmd(ctx context.Context) func(*testscript.TestScript, bool, []string) {
	return func(ts *testscript.TestScript, neg bool, args []string) {
		if neg {
			ts.Fatalf("intent-check-fill does not support negation")
		}
		args, err := unquote(args)
		if err != nil || len(args) != 15 {
			ts.Fatalf("intent-check-fill expects owner recipient filler settlement token-in token-out nonce order-total fill-amount filled-total owner-baseline owner-allowance minimum route quote")
		}
		owner, recipient, filler, settlement := args[0], args[1], args[2], args[3]
		tokenIn, tokenOut := args[4], args[5]
		nonce, err := strconv.ParseUint(args[6], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-fill nonce: %s", err)
		}
		orderTotal, err := strconv.ParseInt(args[7], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-fill order total: %s", err)
		}
		fillAmount, err := strconv.ParseInt(args[8], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-fill amount: %s", err)
		}
		filledTotal, err := strconv.ParseInt(args[9], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-fill filled total: %s", err)
		}
		ownerBaseline, err := strconv.ParseInt(args[10], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-fill owner baseline: %s", err)
		}
		ownerAllowance, err := strconv.ParseInt(args[11], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-fill allowance: %s", err)
		}
		minimumOutput, err := strconv.ParseInt(args[12], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-fill minimum: %s", err)
		}
		expectedRoute, expectedQuote := args[13], ""
		if len(args) == 15 {
			expectedQuote = args[14]
		}
		if len(args) != 15 {
			ts.Fatalf("intent-check-fill expects route and quoteArr after the minimum")
		}

		state := intentState(ts)
		fill := state.lastFill
		if fill == nil {
			ts.Fatalf("last settlement Execute transaction emitted no IntentFilled event")
		}
		if fill.owner != owner || fill.recipient != recipient || fill.filler != filler || fill.nonce != nonce || fill.input != fillAmount || fill.filled != filledTotal || fill.route != expectedRoute || fill.quote != expectedQuote {
			ts.Fatalf("IntentFilled mismatch: got %+v", *fill)
		}
		if fill.output < minimumOutput {
			ts.Fatalf("Router output %d is below signed prorated minimum %d", fill.output, minimumOutput)
		}
		if fillAmount <= 0 || fillAmount > orderTotal || filledTotal > orderTotal {
			ts.Fatalf("invalid asserted fill amount/state: fill=%d total=%d filled=%d", fillAmount, orderTotal, filledTotal)
		}
		state.totalInput += fill.input
		state.totalOutput += fill.output
		state.filledInputs[fmt.Sprintf("%s:%d", owner, nonce)] = filledTotal

		expectIntentInt(ctx, ts, fmt.Sprintf("gno.land/r/gnoswap/intent/settlement.GetFilled(%q, %d)", owner, nonce), filledTotal)
		expectIntentBool(ctx, ts, fmt.Sprintf("gno.land/r/gnoswap/intent/settlement.IsCancelled(%q, %d)", owner, nonce), false)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenIn, owner), ownerBaseline-state.totalInput)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, recipient), state.totalOutput)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenIn, settlement), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, settlement), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, filler), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.Allowance(%q, %q)", tokenIn, owner, settlement), ownerAllowance)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.Allowance(%q, %q)", tokenIn, settlement, intentRouterAddress), 0)
	}
}

func intentCheckUntouchedCmd(ctx context.Context) func(*testscript.TestScript, bool, []string) {
	return func(ts *testscript.TestScript, neg bool, args []string) {
		if neg {
			ts.Fatalf("intent-check-untouched does not support negation")
		}
		args, err := unquote(args)
		if err != nil || len(args) != 10 {
			ts.Fatalf("intent-check-untouched expects owner recipient filler settlement token-in token-out nonce owner-balance allowance cancelled")
		}
		owner, recipient, filler, settlement := args[0], args[1], args[2], args[3]
		tokenIn, tokenOut := args[4], args[5]
		nonce, err := strconv.ParseUint(args[6], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-untouched nonce: %s", err)
		}
		ownerBalance, err := strconv.ParseInt(args[7], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-untouched owner balance: %s", err)
		}
		allowance, err := strconv.ParseInt(args[8], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-untouched allowance: %s", err)
		}
		cancelled := false
		if len(args) == 10 {
			cancelled = args[9] == "true"
		} else {
			ts.Fatalf("intent-check-untouched expects cancelled state")
		}
		state := intentState(ts)
		expectIntentInt(ctx, ts, fmt.Sprintf("gno.land/r/gnoswap/intent/settlement.GetFilled(%q, %d)", owner, nonce), state.filledInputs[fmt.Sprintf("%s:%d", owner, nonce)])
		expectIntentBool(ctx, ts, fmt.Sprintf("gno.land/r/gnoswap/intent/settlement.IsCancelled(%q, %d)", owner, nonce), cancelled)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenIn, owner), ownerBalance)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, recipient), state.totalOutput)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenIn, settlement), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, settlement), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, filler), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.Allowance(%q, %q)", tokenIn, owner, settlement), allowance)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.Allowance(%q, %q)", tokenIn, settlement, intentRouterAddress), 0)
	}
}

func intentCheckRollbackCmd(ctx context.Context) func(*testscript.TestScript, bool, []string) {
	return func(ts *testscript.TestScript, neg bool, args []string) {
		if neg {
			ts.Fatalf("intent-check-rollback does not support negation")
		}
		args, err := unquote(args)
		if err != nil || len(args) != 9 {
			ts.Fatalf("intent-check-rollback expects owner recipient filler settlement token-in token-out nonce owner-balance allowance")
		}
		owner, recipient, filler, settlement := args[0], args[1], args[2], args[3]
		tokenIn, tokenOut := args[4], args[5]
		nonce, err := strconv.ParseUint(args[6], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-rollback nonce: %s", err)
		}
		ownerBalance, err := strconv.ParseInt(args[7], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-rollback owner balance: %s", err)
		}
		allowance, err := strconv.ParseInt(args[8], 10, 64)
		if err != nil {
			ts.Fatalf("intent-check-rollback allowance: %s", err)
		}
		state := intentState(ts)
		if state.lastFailure == "" {
			ts.Fatalf("expected previous Router failure to be recorded")
		}
		expectIntentInt(ctx, ts, fmt.Sprintf("gno.land/r/gnoswap/intent/settlement.GetFilled(%q, %d)", owner, nonce), 0)
		expectIntentBool(ctx, ts, fmt.Sprintf("gno.land/r/gnoswap/intent/settlement.IsCancelled(%q, %d)", owner, nonce), false)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenIn, owner), ownerBalance)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, recipient), state.totalOutput)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenIn, settlement), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, settlement), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.BalanceOf(%q)", tokenOut, filler), 0)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.Allowance(%q, %q)", tokenIn, owner, settlement), allowance)
		expectIntentInt(ctx, ts, fmt.Sprintf("%s.Allowance(%q, %q)", tokenIn, settlement, intentRouterAddress), 0)
	}
}

func expectIntentInt(ctx context.Context, ts *testscript.TestScript, expression string, expected int64) {
	output, _, err := runIntentGnokey(ctx, ts, []string{"query", "vm/qeval", "--data", expression})
	if err != nil {
		ts.Fatalf("qeval %q failed: %s", expression, err)
	}
	actual, err := parseGnoInt(output)
	if err != nil {
		ts.Fatalf("qeval %q returned %q: %s", expression, strings.TrimSpace(output), err)
	}
	if actual != expected {
		ts.Fatalf("qeval %q = %d, want %d", expression, actual, expected)
	}
}

func expectIntentBool(ctx context.Context, ts *testscript.TestScript, expression string, expected bool) {
	output, _, err := runIntentGnokey(ctx, ts, []string{"query", "vm/qeval", "--data", expression})
	if err != nil {
		ts.Fatalf("qeval %q failed: %s", expression, err)
	}
	actual, err := parseGnoBool(output)
	if err != nil {
		ts.Fatalf("qeval %q returned %q: %s", expression, strings.TrimSpace(output), err)
	}
	if actual != expected {
		ts.Fatalf("qeval %q = %t, want %t", expression, actual, expected)
	}
}

var (
	intentGasResult    = regexp.MustCompile(`(?m)^GAS USED:\s*([0-9]+)\s*$`)
	intentEventsResult = regexp.MustCompile(`(?m)^EVENTS:\s*(\[.*\])\s*$`)
	gnoIntResult       = regexp.MustCompile(`\((-?[0-9]+) int64\)`)
	gnoBoolResult      = regexp.MustCompile(`\((true|false) bool\)`)
	gnoStringResult    = regexp.MustCompile(`\("([^"]+)" string\)`)
)

func parseGnoInt(output string) (int64, error) {
	match := gnoIntResult.FindStringSubmatch(output)
	if len(match) != 2 {
		return 0, fmt.Errorf("expected an int64 qeval result")
	}
	return strconv.ParseInt(match[1], 10, 64)
}

func parseGnoBool(output string) (bool, error) {
	match := gnoBoolResult.FindStringSubmatch(output)
	if len(match) != 2 {
		return false, fmt.Errorf("expected a bool qeval result")
	}
	return match[1] == "true", nil
}

func parseGnoString(output string) (string, error) {
	match := gnoStringResult.FindStringSubmatch(output)
	if len(match) != 2 {
		return "", fmt.Errorf("expected a string qeval result")
	}
	return match[1], nil
}

func intentGasSummaryCmd(ts *testscript.TestScript, neg bool, args []string) {
	if neg || len(args) != 0 {
		ts.Fatalf("intent-gas-summary takes no arguments and does not support negation")
	}
	state := intentState(ts)
	fmt.Fprintf(ts.Stdout(), "intent execution gas: txs=%d total=%d max=%d\n", state.intentTxCount, state.intentGasTotal, state.intentGasMax)
}

func intentState(ts *testscript.TestScript) *intentScriptState {
	state, ok := ts.Value(intentStateKey{}).(*intentScriptState)
	if !ok || state == nil {
		ts.Fatalf("intent harness state was not initialized")
	}
	return state
}
