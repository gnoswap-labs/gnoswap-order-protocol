#!/usr/bin/env bash
#
# Run scenario filetests one file at a time so each scenario's println output
# is printed right under its own header (gno test buffers stdout per package
# otherwise, mixing the logs of every filetest).
#
#   misc/scenario/run.sh [filter]   # filter: regex on the filetest file name
#
# Every module under tests/scenario/ (at any depth) is run; none is not an error.
# Tests must be linked first (`make setup`). Environment overrides:
#   GNO            gno binary             (<repo>/tmp/bin/gno)
#   GNO_DIR        gno checkout           (<repo>/tmp/gno)
#   SCENARIO_ROOT  scenario modules root  (<repo>/tests/scenario)
#   GNO_FLAGS      extra `gno test` flags (e.g. "-v -print-events")
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GNO="${GNO:-$ROOT/tmp/bin/gno}"
GNO_DIR="${GNO_DIR:-$ROOT/tmp/gno}"
SCENARIO_ROOT="${SCENARIO_ROOT:-$ROOT/tests/scenario}"
GNO_FLAGS="${GNO_FLAGS:--v}"
FILTER="${1:-}"

# Lifecycle scenarios must reach their end; expected rejections are caught inline.
python3 "$ROOT/misc/scenario/golden.py" --root "$SCENARIO_ROOT" || exit 1

passed=0
unit_passed=0
failed=()

shopt -s nullglob
# Discover modules recursively, like setup.py's discover_modules(), so nested
# modules (e.g. tests/scenario/<name>/v0) are run too.
modfiles=()
if [[ -d "$SCENARIO_ROOT" ]]; then
  while IFS= read -r modfile; do
    modfiles+=("$modfile")
  done < <(find "$SCENARIO_ROOT" -name gnomod.toml -type f | LC_ALL=C sort)
fi

for modfile in ${modfiles[@]+"${modfiles[@]}"}; do
  dir="$(dirname "$modfile")"
  module=$(sed -n 's/^module *= *"gno.land\/\(.*\)"/\1/p' "$modfile")
  [[ -n "$module" ]] || { echo "error: no module in $modfile" >&2; exit 1; }
  pkg_dir="./gno.land/$module"

  unit_files=("$dir"/*_test.gno)
  if [[ ${#unit_files[@]} -gt 0 ]]; then
    echo "━━━ $module unit tests"
    # Unit tests use function names; filetests use their package/file path.
    # shellcheck disable=SC2086
    if "$GNO" test -C "$GNO_DIR/examples" $GNO_FLAGS -run '^Test' "$pkg_dir"; then
      unit_passed=$((unit_passed + 1))
    else
      failed+=("$module unit tests")
    fi
    echo
  fi

  for file in "$dir"/*_filetest.gno; do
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
done

echo "scenario: ${passed} passed, ${#failed[@]} failed"
echo "scenario unit packages: ${unit_passed} passed"
if [[ ${#failed[@]} -gt 0 ]]; then
  printf '  FAIL %s\n' "${failed[@]}"
  exit 1
fi
