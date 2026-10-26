#!/usr/bin/env bash
#
# Run txtar integration tests against an in-process gno.land node.
#
#   misc/integration/run.sh            # every test under tests/integration/testdata
#   misc/integration/run.sh <name>...  # specific tests (see `make list-integration`)
#
# Tests must be linked first (`make setup`). Environment overrides:
#   GNO_DIR   gno checkout (<repo>/tmp/gno)
#   UPDATE=1  rewrite expected output in the txtar files (UPDATE_SCRIPTS)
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

env_args=()
[[ "${UPDATE:-0}" == "1" ]] && env_args+=(UPDATE_SCRIPTS=true)

passed=0
failed=()
cd "$INTEGRATION_DIR"
for name in "${tests[@]}"; do
  echo "━━━ $name"
  if env ${env_args[@]+"${env_args[@]}"} go test -count=1 -v . -run "TestTestdata/^${name}\$"; then
    passed=$((passed + 1))
  else
    failed+=("$name")
  fi
done

echo
echo "integration: ${passed} passed, ${#failed[@]} failed"
if [[ ${#failed[@]} -gt 0 ]]; then
  printf '  FAIL %s\n' "${failed[@]}"
  exit 1
fi
