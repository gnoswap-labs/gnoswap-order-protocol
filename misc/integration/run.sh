#!/usr/bin/env bash
#
# Run txtar integration tests against in-process gno.land nodes.
#
#   misc/integration/run.sh            # every test under tests/integration/testdata
#   misc/integration/run.sh <name>...  # specific tests (see `make list-integration`)
#
# All selected tests run in one `go test` invocation. The gno testscript
# harness runs each txtar in parallel on its own node, so the total time is
# about that of the slowest test instead of the sum of all of them.
#
# Tests must be linked first (`make setup`). Environment overrides:
#   GNO_DIR     gno checkout (<repo>/tmp/gno)
#   PARALLEL=N  run at most N tests at once (go test -parallel; default GOMAXPROCS)
#   SEQ=1       run the tests one after another (SEQ_TS)
#   TIMEOUT=D   overall go test timeout for all selected tests (default 60m)
#   UPDATE=1    rewrite expected output in the txtar files (UPDATE_SCRIPTS)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GNO_DIR="${GNO_DIR:-$ROOT/tmp/gno}"
INTEGRATION_DIR="$GNO_DIR/gno.land/pkg/integration"

[[ -d "$INTEGRATION_DIR" ]] || { echo "error: $INTEGRATION_DIR not found (run \`make init\`)" >&2; exit 1; }

if [[ $# -gt 0 ]]; then
  tests=("$@")
else
  tests=()
  while IFS= read -r name; do
    tests+=("$name")
  done < <(python3 "$ROOT/misc/setup/setup.py" --list-tests)
fi

if [[ ${#tests[@]} -eq 0 ]]; then
  echo "no integration tests found"
  exit 0
fi

# Build the receipt-waiting test client against the pinned Gno SDK.
BIN_DIR="$(dirname "$GNO_DIR")/bin"
mkdir -p "$BIN_DIR"
go -C "$GNO_DIR" build -o "$BIN_DIR/order-claim-tx" "$ROOT/misc/integration/claimtx/main.go"
export PATH="$BIN_DIR:$PATH"

env_args=()
[[ "${UPDATE:-0}" == "1" ]] && env_args+=(UPDATE_SCRIPTS=true)
[[ "${SEQ:-0}" == "1" ]] && env_args+=(SEQ_TS=true)

go_args=(-count=1 -v -timeout "${TIMEOUT:-60m}")
[[ -n "${PARALLEL:-}" ]] && go_args+=(-parallel "$PARALLEL")

# One anchored alternation selects exactly the requested subtests.
pattern="$(IFS='|'; echo "${tests[*]}")"

echo "━━━ ${#tests[@]} test(s): ${tests[*]}"

output="$(mktemp)"
trap 'rm -f "$output"' EXIT

cd "$INTEGRATION_DIR"
status=0
env ${env_args[@]+"${env_args[@]}"} go test "${go_args[@]}" . -run "TestTestdata/^(${pattern})\$" 2>&1 | tee "$output" || status=$?

passed=()
failed=()
missing=()
for name in "${tests[@]}"; do
  if grep -Eq -- "--- PASS: TestTestdata/${name} " "$output"; then
    passed+=("$name")
  elif grep -Eq -- "--- FAIL: TestTestdata/${name} " "$output"; then
    failed+=("$name")
  else
    missing+=("$name")
  fi
done

echo
echo "integration: ${#passed[@]} passed, ${#failed[@]} failed"
[[ ${#failed[@]} -gt 0 ]] && printf '  FAIL %s\n' "${failed[@]}"
[[ ${#missing[@]} -gt 0 ]] && printf '  NOT RUN %s\n' "${missing[@]}"

if [[ ${#failed[@]} -gt 0 || ${#missing[@]} -gt 0 || $status -ne 0 ]]; then
  exit 1
fi
