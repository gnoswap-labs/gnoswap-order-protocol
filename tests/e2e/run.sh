#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GNO_COMMIT="${E2E_GNO_COMMIT:?E2E_GNO_COMMIT is required}"
GNOSWAP_COMMIT="${E2E_GNOSWAP_COMMIT:?E2E_GNOSWAP_COMMIT is required}"
LOG_ROOT="${E2E_LOG_DIR:-$ROOT/logs/e2e}"
SCENARIO="${E2E_SCENARIO:-all}"
TEST_FILTER="${E2E_TEST:-}"
IMAGE=gnoswap-limit-order-e2e:local

command -v docker >/dev/null || { echo "error: Docker CLI is required" >&2; exit 1; }
command -v git >/dev/null || { echo "error: git is required to verify prepared source pins" >&2; exit 1; }

verify_source() {
  local name="$1" expected="$2" worktree="$ROOT/tmp/$1" git_dir="$ROOT/tmp/.bootstrap/$1.git" actual
  if [[ ! -d "$worktree" || ! -d "$git_dir" ]]; then
    echo "error: prepared $name source is missing; run make init GNO_VERSION=$GNO_COMMIT GNOSWAP_VERSION=$GNOSWAP_COMMIT" >&2
    exit 1
  fi
  actual="$(git --git-dir="$git_dir" rev-parse HEAD)"
  if [[ "$actual" != "$expected" ]]; then
    echo "error: $name source is $actual, expected pinned commit $expected" >&2
    echo "run: make init GNO_VERSION=$GNO_COMMIT GNOSWAP_VERSION=$GNOSWAP_COMMIT" >&2
    exit 1
  fi
}

verify_source gno "$GNO_COMMIT"
verify_source gnoswap "$GNOSWAP_COMMIT"

mkdir -p "$LOG_ROOT"
LOG_ROOT="$(cd "$LOG_ROOT" && pwd)"
RUN_DIR="$(mktemp -d "$LOG_ROOT/run-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")"
printf 'E2E artifacts: %s\n' "$RUN_DIR"
printf 'Pinned GNO: %s\nPinned GnoSwap: %s\n' "$GNO_COMMIT" "$GNOSWAP_COMMIT"
printf 'Scenario: %s\nIntegration fixture: %s\n' "$SCENARIO" "${TEST_FILTER:-all order_limit fixtures}"

if ! docker build --progress=plain \
  --file "$ROOT/tests/e2e/Dockerfile" \
  --tag "$IMAGE" \
  --build-arg "GNO_COMMIT=$GNO_COMMIT" \
  --build-arg "GNOSWAP_COMMIT=$GNOSWAP_COMMIT" \
  "$ROOT" 2>&1 | tee "$RUN_DIR/docker-build.log"; then
  echo "error: Docker image build failed; see $RUN_DIR/docker-build.log" >&2
  exit 1
fi

run_status=0
if docker run --rm --network none \
  --mount "type=bind,source=$RUN_DIR,target=/artifacts" \
  --env "E2E_SCENARIO=$SCENARIO" \
  --env "E2E_TEST=$TEST_FILTER" \
  "$IMAGE" 2>&1 | tee "$RUN_DIR/container.log"; then
  :
else
  run_status=$?
fi

printf 'E2E artifacts: %s\n' "$RUN_DIR"
exit "$run_status"
