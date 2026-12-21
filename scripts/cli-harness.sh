#!/bin/bash
# End-to-end harness for the shipped `tartelet` binary.
#
# Builds Tartelet.app when TARTELET_CLI is unset, then runs CLIBinaryHarnessTests,
# CLIBinaryHarnessSlotsGenerationTests, CLIBinaryHarnessSlotsRestartTests, VMCRUDHarnessTests, VMGuestHarnessTests,
# VMExecHarnessTests, VMCopyFileHarnessTests, SettingsCLIBinaryHarnessTests, CLIBinaryHarnessPoolTests, CLIBinaryHarnessImagesTests,
# AuthCLIBinaryHarnessTests, CLIBinaryHarnessKeepAwakeTests, CLIBinaryHarnessPruneTests, CLICompletionHarnessTests,
# MCPCLIBinaryHarnessTests, CLIBinaryHarnessOpsTests, CLIBinaryHarnessAnalyticsTests, CLIBinaryHarnessStepAnalyticsTests,
# CLIBinaryHarnessHookAnalyticsTests, CLIBinaryHarnessHookSafetyTests, CLIBinaryHarnessFleetTests, CLIBinaryHarnessFleetHostsTests,
# CLIBinaryHarnessDiagnoseTests, CLIBinaryHarnessDiagnoseEvidenceTests, CLIBinaryHarnessAutotuneTests, CLIBinaryHarnessAutotuneHoldoutTests, CLIBinaryHarnessAutotuneSafetyTests, CLIBinaryHarnessAutotuneRollbackTests, CLIBinaryHarnessHooksTests, ReadOnlyCLIBinaryHarnessTests,
# CLIBinaryHarnessDaemonTests, CLIBinaryHarnessLoginRestoreTests, SSHConfigCLIBinaryHarnessTests, CLIBinaryHarnessAuditTests,
# CLIBinaryHarnessTasksTests, CLIBinaryHarnessLayoutTests, CLIBinaryHarnessLayoutAgentTests, CLIBinaryHarnessLayoutHostTests, LayoutReviewTests, and CLIBinaryHarnessLayoutSizeTests: the real helper as a subprocess,
# the control socket named by TARTELET_CONTROL_SOCKET, and a ControlServer with fakes in place of Tart, VMs and the Keychain.
# Daemon tests start the real headless process. Login-restore tests also start Tartelet.app with --daemon --login.
# Needs no Tart guest. Later tickets reuse this script and CLIBinaryHarness.
#
# Usage: scripts/cli-harness.sh [derived-data-dir]
# Set TARTELET_MAIN_CLI to the helper built from main for a byte comparison of both streams and the exit status.
set -euo pipefail
cd "$(dirname "$0")/.."

derived="${1:-${TMPDIR:-/tmp}/tartelet-build}"
helper="$derived/Build/Products/Release/Tartelet.app/Contents/Helpers/tartelet"
if [ -z "${TARTELET_CLI:-}" ]; then
  if [ ! -x "$helper" ]; then
    scripts/build-app.sh "$derived"
  fi
  TARTELET_CLI="$helper"
fi
if [ ! -x "$TARTELET_CLI" ]; then
  echo "error: TARTELET_CLI is not an executable: $TARTELET_CLI" >&2
  exit 1
fi
export TARTELET_CLI
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
if ! command -v fish >/dev/null 2>&1; then
  echo "error: fish is required to drive the generated fish completion script" >&2
  exit 1
fi

log=$(mktemp -t cli-harness)
trap 'status=$?; if [ "$status" -ne 0 ] && [ -f "$log" ]; then echo "== CLI binary harness log (last 80 lines)"; tail -80 "$log"; fi; rm -f "$log"' EXIT
echo "== CLI binary harness: $TARTELET_CLI"
set +e
ruby scripts/check-test-leftovers.rb Packages/Control --filter 'CLIBinaryHarnessTests|CLIBinaryHarnessSlotsGenerationTests|CLIBinaryHarnessSlotsRestartTests|VMCRUDHarnessTests|VMGuestHarnessTests|VMExecHarnessTests|VMCopyFileHarnessTests|SettingsCLIBinaryHarnessTests|CLIBinaryHarnessPoolTests|CLIBinaryHarnessImagesTests|AuthCLIBinaryHarnessTests|CLIBinaryHarnessKeepAwakeTests|CLIBinaryHarnessPruneTests|CLICompletionHarnessTests|MCPCLIBinaryHarnessTests|CLIBinaryHarnessOpsTests|CLIBinaryHarnessAnalyticsTests|CLIBinaryHarnessStepAnalyticsTests|CLIBinaryHarnessHookAnalyticsTests|CLIBinaryHarnessHookSafetyTests|CLIBinaryHarnessFleetTests|CLIBinaryHarnessFleetHostsTests|CLIBinaryHarnessDiagnoseTests|CLIBinaryHarnessDiagnoseEvidenceTests|CLIBinaryHarnessAutotuneTests|CLIBinaryHarnessAutotuneHoldoutTests|CLIBinaryHarnessAutotuneSafetyTests|CLIBinaryHarnessAutotuneRollbackTests|CLIBinaryHarnessHooksTests|ReadOnlyCLIBinaryHarnessTests|CLIBinaryHarnessDaemonTests|CLIBinaryHarnessLoginRestoreTests|SSHConfigCLIBinaryHarnessTests|CLIBinaryHarnessAuditTests|CLIBinaryHarnessTasksTests|CLIBinaryHarnessLayoutTests|CLIBinaryHarnessLayoutAgentTests|CLIBinaryHarnessLayoutHostTests|LayoutReviewTests|CLIBinaryHarnessLayoutSizeTests' 2>&1 | tee "$log"
rc=${PIPESTATUS[0]}
set -e
grep -E "^Test Case '.*' (passed|failed|skipped)" "$log" || true
passed=$(grep -cE "^Test Case '.*' passed" "$log" || true)
skipped=$(grep -cE "^Test Case '.*' skipped" "$log" || true)
if [ "$rc" -ne 0 ] || grep -qE "^Test Case '.*' failed" "$log"; then
  grep -E ": error: " "$log" || true
  tail -40 "$log"
  echo "FAILED: CLI binary harness (swift test exited $rc)"
  exit 1
fi
if [ "$skipped" -ne 0 ]; then
  echo "FAILED: CLI binary harness skipped $skipped tests; TARTELET_CLI must be set"
  exit 1
fi
if [ "$passed" -lt 282 ]; then
  echo "FAILED: CLI binary harness ran $passed tests, expected at least 282"
  exit 1
fi
echo "ok: $passed tests passed"
