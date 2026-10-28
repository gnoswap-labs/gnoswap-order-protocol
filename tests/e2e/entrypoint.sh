#!/usr/bin/env bash
set -euo pipefail

ROOT=/app
ARTIFACTS=/artifacts
SCENARIO="${E2E_SCENARIO:-all}"
TEST_FILTER="${E2E_TEST:-}"

SUITE_STATE=/tmp/limit-order-e2e-state
mkdir -p "$ARTIFACTS"
export GNOROOT="$ROOT/tmp/gno"
export GNO_DIR="$ROOT/tmp/gno"
export PATH="$ROOT/tmp/bin:$PATH"

printf 'Preparing isolated source tree at pinned revisions...\n'
if ! python3 "$ROOT/misc/setup/setup.py" \
  --gno "$ROOT/tmp/gno" \
  --gnoswap "$ROOT/tmp/gnoswap" \
  2>&1 | tee "$ARTIFACTS/setup.log"; then
  echo "error: container dependency setup failed; see $ARTIFACTS/setup.log" >&2
  exit 1
fi

fixtures=()
while IFS= read -r name; do
  [[ "$name" == order_limit_* ]] || continue
  if [[ -z "$TEST_FILTER" || "$TEST_FILTER" == "$name" ]]; then
    fixtures+=("$name")
  fi
done < <(python3 "$ROOT/misc/setup/setup.py" --list-tests)

if [[ -n "$TEST_FILTER" && ${#fixtures[@]} -eq 0 ]]; then
  echo "error: TEST '$TEST_FILTER' is not an order_limit integration fixture" >&2
  exit 2
fi
if [[ ${#fixtures[@]} -eq 0 ]]; then
  echo "error: no order_limit integration fixtures were linked" >&2
  exit 1
fi

printf 'Running Docker E2E suite (scenario=%s, runs=1)...\n' "$SCENARIO"
suite_status=0
if "$ROOT/tmp/bin/limit-order-test" suite \
  --root "$ROOT" \
  --state "$SUITE_STATE" \
  --scenario "$SCENARIO" \
  --runs 1 \
  2>&1 | tee "$ARTIFACTS/suite.log"; then
  :
else
  suite_status=$?
fi

python3 - "$SUITE_STATE" "$ARTIFACTS/suite-state" <<'PY'
import shutil
import sys
from pathlib import Path

source, destination = map(Path, sys.argv[1:])
destination.mkdir(parents=True, exist_ok=True)
safe_files = {
    "setup-transactions.json",
    "transactions.json",
    "report.json",
    "node.log",
    "keeper.log",
    "keeper-stdout.log",
}
summary = source / "suite.json"
if summary.is_file() and not summary.is_symlink():
    shutil.copy2(summary, destination / summary.name)
for run in sorted(source.glob("run-*")):
    if not run.is_dir() or run.is_symlink():
        continue
    for scenario in sorted(run.iterdir()):
        if not scenario.is_dir() or scenario.is_symlink():
            continue
        for name in safe_files:
            artifact = scenario / name
            if artifact.is_file() and not artifact.is_symlink():
                target = destination / artifact.relative_to(source)
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(artifact, target)
PY

printf 'Running %s actual-node integration fixture(s)...\n' "${#fixtures[@]}"
integration_status=0
if bash "$ROOT/misc/integration/run.sh" "${fixtures[@]}" \
  2>&1 | tee "$ARTIFACTS/integration.log"; then
  :
else
  integration_status=$?
fi

export E2E_SUITE_STATUS="$suite_status"
export E2E_INTEGRATION_STATUS="$integration_status"
export E2E_SCENARIO="$SCENARIO"
export E2E_TEST_FILTER="$TEST_FILTER"
export E2E_FIXTURES="${fixtures[*]}"
python3 <<'PY'
import json
import os
from datetime import datetime, timezone

report = {
    "gnoCommit": os.environ["GNO_COMMIT"],
    "gnoswapCommit": os.environ["GNOSWAP_COMMIT"],
    "scenario": os.environ["E2E_SCENARIO"],
    "testFilter": os.environ["E2E_TEST_FILTER"],
    "fixtures": os.environ["E2E_FIXTURES"].split(),
    "suiteExitCode": int(os.environ["E2E_SUITE_STATUS"]),
    "integrationExitCode": int(os.environ["E2E_INTEGRATION_STATUS"]),
    "finishedAt": datetime.now(timezone.utc).isoformat(),
}
with open("/artifacts/result.json", "w", encoding="utf-8") as output:
    json.dump(report, output, indent=2)
    output.write("\n")
PY

if [[ "$suite_status" -ne 0 || "$integration_status" -ne 0 ]]; then
  printf 'E2E failed: suite=%s integration=%s\n' "$suite_status" "$integration_status" >&2
  exit 1
fi
printf 'E2E passed. Reports and logs are under %s.\n' "$ARTIFACTS"
