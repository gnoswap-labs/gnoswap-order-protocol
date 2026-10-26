#!/usr/bin/env bash
#
# Run a command, stream its output to the terminal, and save it under logs/.
#
#   misc/logrun/logrun.sh <name> <command> [args...]
#
# Writes logs/<name>-<timestamp>.log and refreshes logs/<name>-latest.log.
# The command's exit status is preserved.
#
# Environment overrides:
#   LOG_DIR   log directory (<repo>/logs)
#   NO_LOG=1  run the command without saving a log file
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOG_DIR="${LOG_DIR:-$ROOT/logs}"

if [[ $# -lt 2 ]]; then
  echo "usage: $0 <name> <command> [args...]" >&2
  exit 2
fi

name="$1"
shift

if [[ "${NO_LOG:-0}" == "1" ]]; then
  exec "$@"
fi

mkdir -p "$LOG_DIR"
log_file="$LOG_DIR/${name}-$(date +%Y%m%d-%H%M%S).log"

{
  echo "# command: $*"
  echo "# started: $(date '+%Y-%m-%d %H:%M:%S %z')"
  echo
} >"$log_file"

"$@" 2>&1 | tee -a "$log_file"
status=${PIPESTATUS[0]}

{
  echo
  echo "# finished: $(date '+%Y-%m-%d %H:%M:%S %z') (exit $status)"
} >>"$log_file"

ln -sf "$(basename "$log_file")" "$LOG_DIR/${name}-latest.log"
echo "log: ${log_file#"$ROOT"/}" >&2

exit "$status"
