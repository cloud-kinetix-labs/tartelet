#!/bin/bash
# Every `tartelet slots` check in one command: the planner case by case, the Slots folder's files, and every slots
# command and refusal run through the real `tartelet` command and the real app server on a temporary socket, with fakes
# in place of Tart, VMs and the external pool. Needs no Tart and no VM.
# A filter that matches nothing still exits 0, so each suite must report at least as many passed tests as it has today.
set -euo pipefail
cd "$(dirname "$0")/.."
log=$(mktemp -t slots-check)
trap 'rm -f "$log"' EXIT
status=0

check() {
  local package=$1 filter=$2 minimum=$3 rc=0 passed
  echo "== $package: $filter"
  swift test --package-path "$package" --filter "$filter" >"$log" 2>&1 || rc=$?
  grep -E "^Test Case '.*' (passed|failed)" "$log" || true
  passed=$(grep -cE "^Test Case '.*' passed" "$log" || true)
  if [ "$rc" -ne 0 ] || grep -qE "^Test Case '.*' failed" "$log"; then
    grep -E ": error: " "$log" || true
    tail -40 "$log"
    echo "FAILED: $package $filter (swift test exited $rc)"
    status=1
  elif [ "$passed" -lt "$minimum" ]; then
    echo "FAILED: $package $filter ran $passed tests, expected at least $minimum"
    status=1
  else
    echo "ok: $passed tests passed"
  fi
}

check Packages/VirtualMachine "SlotPlannerTests|FileSlotStoreTests" 15
check Packages/Control "SlotCommandScenarioTests|SlotCarryOutScenarioTests|SlotOverlapTests|ControlFlagKindTests" 27
exit "$status"
