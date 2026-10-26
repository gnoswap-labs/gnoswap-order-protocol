#!/usr/bin/env bash
#
# Run scenario filetests one file at a time so each scenario's println output
# is printed right under its own header (gno test buffers stdout per package
# otherwise, mixing the logs of every filetest).
#
#   misc/scenario/run.sh [filter]   # filter: regex on the filetest file name
#
# Tests must be linked first (`make setup`). Environment overrides:
#   GNO           gno binary            (<repo>/tmp/bin/gno)
#   GNO_DIR       gno checkout          (<repo>/tmp/gno)
#   SCENARIO_DIR  local filetest dir    (<repo>/tests/scenario/dca_order)
#   GNO_FLAGS     extra `gno test` flags (e.g. "-v -print-events")
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GNO="${GNO:-$ROOT/tmp/bin/gno}"
GNO_DIR="${GNO_DIR:-$ROOT/tmp/gno}"
SCENARIO_DIR="${SCENARIO_DIR:-$ROOT/tests/scenario/dca_order}"
GNO_FLAGS="${GNO_FLAGS:--v}"
FILTER="${1:-}"

module=$(sed -n 's/^module *= *"gno.land\/\(.*\)"/\1/p' "$SCENARIO_DIR/gnomod.toml")
[[ -n "$module" ]] || { echo "error: no module in $SCENARIO_DIR/gnomod.toml" >&2; exit 1; }
pkg_dir="./gno.land/$module"

passed=0
failed=()
for file in "$SCENARIO_DIR"/*_filetest.gno; do
  name="$(basename "$file")"
  if [[ -n "$FILTER" ]] && ! [[ "$name" =~ $FILTER ]]; then
    continue
  fi

  echo "━━━ $name"
  # gno matches -run per path element, so pass the full "<pkg>/<file>" path.
  # shellcheck disable=SC2086
  if "$GNO" test -C "$GNO_DIR/examples" $GNO_FLAGS -run "^${pkg_dir}/${name}\$" "$pkg_dir"; then
    passed=$((passed + 1))
  else
    failed+=("$name")
  fi
  echo
done

echo "scenario: ${passed} passed, ${#failed[@]} failed"
if [[ ${#failed[@]} -gt 0 ]]; then
  printf '  FAIL %s\n' "${failed[@]}"
  exit 1
fi
