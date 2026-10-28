#!/usr/bin/env bash
set -euo pipefail

ROOT=/app
ARTIFACTS=/artifacts
SCENARIO="${E2E_SCENARIO:-all}"
TEST_FILTER="${E2E_TEST:-}"

SUITE_STATE=/tmp/dca-order-e2e-state
mkdir -p "$ARTIFACTS"
export GNOROOT="$ROOT/tmp/gno"
export GNO_DIR="$ROOT/tmp/gno"
export PATH="$ROOT/tmp/bin:$PATH"
started=$(date +%s)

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
  [[ "$name" == order_dca_* ]] || continue
  if [[ -z "$TEST_FILTER" || "$TEST_FILTER" == "$name" ]]; then
    fixtures+=("$name")
  fi
done < <(python3 "$ROOT/misc/setup/setup.py" --list-tests)

if [[ -n "$TEST_FILTER" && ${#fixtures[@]} -eq 0 ]]; then
  echo "error: TEST '$TEST_FILTER' is not an order_dca integration fixture" >&2
  exit 2
fi
if [[ ${#fixtures[@]} -eq 0 ]]; then
  echo "error: no order_dca integration fixtures were linked" >&2
  exit 1
fi

# The native fixtures run alongside the live suite: both wait on real block
# time, so running them concurrently keeps the whole check within minutes.
printf 'Running %s actual-node integration fixture(s) in the background...\n' "${#fixtures[@]}"
(
  status=0
  bash "$ROOT/misc/integration/run.sh" "${fixtures[@]}" >"$ARTIFACTS/integration.log" 2>&1 || status=$?
  echo "$status" >/tmp/integration.status
) &
integration_pid=$!

printf 'Running the DCA live keeper suite (scenario=%s)...\n' "$SCENARIO"
suite_status=0
if "$ROOT/tmp/bin/dca-order-test" suite \
  --root "$ROOT" \
  --state "$SUITE_STATE" \
  --keeper "$ROOT/tmp/bin/dca-keeper" \
  --scenario "$SCENARIO" \
  2>&1 | tee "$ARTIFACTS/suite.log"; then
  :
else
  suite_status=$?
fi
suite_finished=$(date +%s)

wait "$integration_pid" || true
integration_status="$(cat /tmp/integration.status 2>/dev/null || echo 1)"
tail -n 4 "$ARTIFACTS/integration.log"

# Export reports and logs only: keys, keeper mnemonics and the node
# workspace stay inside the disposable container.
python3 - "$SUITE_STATE" "$ARTIFACTS/suite-state" <<'PY'
import shutil
import sys
from pathlib import Path

source, destination = map(Path, sys.argv[1:])
destination.mkdir(parents=True, exist_ok=True)
summary = source / "suite.json"
if summary.is_file() and not summary.is_symlink():
    shutil.copy2(summary, destination / summary.name)
for scenario in sorted(p for p in source.iterdir() if p.is_dir() and not p.is_symlink()):
    for artifact in sorted(scenario.iterdir()):
        exported = artifact.name in {"accounts.json", "setup-transactions.json", "transactions.json", "report.json", "node.log"} \
            or (artifact.name.startswith("keeper") and artifact.suffix == ".log")
        if exported and artifact.is_file() and not artifact.is_symlink():
            target = destination / scenario.name / artifact.name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(artifact, target)
PY

export E2E_SUITE_STATUS="$suite_status"
export E2E_INTEGRATION_STATUS="$integration_status"
export E2E_SCENARIO="$SCENARIO"
export E2E_TEST_FILTER="$TEST_FILTER"
export E2E_FIXTURES="${fixtures[*]}"
export E2E_SUITE_SECONDS="$((suite_finished - started))"
export E2E_TOTAL_SECONDS="$(($(date +%s) - started))"
python3 <<'PY'
import json
import os
from datetime import datetime, timezone

report = {
    "gnoCommit": os.environ["GNO_COMMIT"],
    "gnoswapCommit": os.environ["GNOSWAP_COMMIT"],
    "keeperRepo": os.environ.get("E2E_KEEPER_REPO", ""),
    "keeperVersion": os.environ.get("E2E_KEEPER_VERSION", ""),
    "keeperCommit": os.environ["KEEPER_COMMIT"],
    "scenario": os.environ["E2E_SCENARIO"],
    "testFilter": os.environ["E2E_TEST_FILTER"],
    "fixtures": os.environ["E2E_FIXTURES"].split(),
    "suiteExitCode": int(os.environ["E2E_SUITE_STATUS"]),
    "integrationExitCode": int(os.environ["E2E_INTEGRATION_STATUS"]),
    "suiteSeconds": int(os.environ["E2E_SUITE_SECONDS"]),
    "totalSeconds": int(os.environ["E2E_TOTAL_SECONDS"]),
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
printf 'E2E passed in %ss. Reports and logs are under %s.\n' "$(($(date +%s) - started))" "$ARTIFACTS"
