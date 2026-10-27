#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GNO_DIR="${GNO_DIR:-${GNOROOT:-$ROOT/tmp/gno}}"
GNOSWAP_DIR="${GNOSWAP_DIR:-$ROOT/tmp/gnoswap}"
EXPECTED_GNO_COMMIT="07e44776c26187830b7dcbd2454991b5a1960378"
EXPECTED_GNOSWAP_COMMIT="e139ad3b4c8676a76f6f97ecbb5aef36e5eabca0"
INTENT_GAS_WANTED="${INTENT_GAS_WANTED:-3000000000}"

if [[ ! -d "$GNO_DIR/gno.land/pkg/integration" || ! -f "$GNO_DIR/go.mod" ]]; then
  echo "error: Gno checkout not found at $GNO_DIR (set GNO_DIR to commit $EXPECTED_GNO_COMMIT)" >&2
  exit 1
fi
if [[ ! -d "$GNOSWAP_DIR/contract/r/gnoswap/router" ]]; then
  echo "error: Router checkout not found at $GNOSWAP_DIR (set GNOSWAP_DIR to commit $EXPECTED_GNOSWAP_COMMIT)" >&2
  exit 1
fi

GNO_DIR="$(cd "$GNO_DIR" && pwd)"
GNOSWAP_DIR="$(cd "$GNOSWAP_DIR" && pwd)"
actual_gno_commit="$(git -C "$GNO_DIR" rev-parse HEAD)"
actual_gnoswap_commit="$(git -C "$GNOSWAP_DIR" rev-parse HEAD)"
if [[ "$actual_gno_commit" != "$EXPECTED_GNO_COMMIT" ]]; then
  echo "error: GNO_DIR is at $actual_gno_commit; expected $EXPECTED_GNO_COMMIT" >&2
  exit 1
fi
if [[ "$actual_gnoswap_commit" != "$EXPECTED_GNOSWAP_COMMIT" ]]; then
  echo "error: GNOSWAP_DIR is at $actual_gnoswap_commit; expected $EXPECTED_GNOSWAP_COMMIT" >&2
  exit 1
fi
if [[ ! "$INTENT_GAS_WANTED" =~ ^[0-9]+$ ]] || (( INTENT_GAS_WANTED == 0 || INTENT_GAS_WANTED > 3000000000 )); then
  echo "error: INTENT_GAS_WANTED must be in 1..3000000000 (the scenario's live-network-matched block cap)" >&2
  exit 1
fi

# The overlay injects one test into the Gno integration package without editing
# either checkout. Its runtime builds a private examples symlink tree; source
# checkouts and their examples remain untouched.
overlay_dir="$(mktemp -d "${TMPDIR:-/tmp}/intent-presign-overlay.XXXXXX")"
trap 'rm -rf "$overlay_dir"' EXIT
python3 -c 'import json,sys; print(json.dumps({"Replace": {sys.argv[1]: sys.argv[2]}}))' \
  "$GNO_DIR/gno.land/pkg/integration/intent_presign_harness_test.go" \
  "$ROOT/experiments/intent/integration/harness_test.go" > "$overlay_dir/overlay.json"

cd "$GNO_DIR"
export GNO_DIR GNOSWAP_DIR
export GNOROOT="$GNO_DIR"
export INTENT_CONTRACT_DIR="$ROOT/experiments/intent/contracts"
export INTENT_TESTDATA_DIR="$ROOT/experiments/intent/integration"
export INTENT_GAS_WANTED
go test -mod=readonly -count=1 -v -overlay="$overlay_dir/overlay.json" ./gno.land/pkg/integration -run '^TestIntentPresignIntegration$'
