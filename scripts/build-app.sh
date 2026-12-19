#!/bin/bash
# Builds a signed Release Tartelet.app with the embedded `tartelet` command, then verifies both signatures
# and that the command answers `help` from inside the bundle. Prints the app's path last.
#
# Usage: scripts/build-app.sh [derived-data-dir] [extra xcodebuild settings...]
#
# The signature is ad hoc, so the build needs no Developer ID identity. An ad hoc signature cannot carry the
# app's team-prefixed keychain-access-groups entitlement, and the app's code never asks for an access group,
# so the entitlements are dropped.
# Coverage is off: the scheme's test plan otherwise instruments `build` too, and an instrumented command writes
# default.profraw into whatever directory an agent runs it from.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${1:-${TMPDIR:-/tmp}/tartelet-build}"
if [ $# -gt 0 ]; then shift; fi

mkdir -p "$derived"
log="$derived/build.log"
xcodegen generate --quiet
if ! xcodebuild -project Tartelet.xcodeproj -scheme Tartelet -configuration Release -derivedDataPath "$derived" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  CLANG_ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO \
  "$@" build > "$log" 2>&1; then
  # Under pipefail a log with no error line, or head closing the pipe early, would end the script before the tail.
  { grep -E 'error:' "$log" || true; } | head -40 >&2
  tail -5 "$log" >&2
  exit 1
fi
echo "BUILD SUCCEEDED (log: $log)"
app="$derived/Build/Products/Release/Tartelet.app"
[ -x "$app/Contents/MacOS/Tartelet" ] || { echo "error: no app at $app" >&2; exit 1; }

for binary in "$app/Contents/MacOS/Tartelet" "$app/Contents/Helpers/tartelet"; do
  # Read all of nm's output first: `nm | grep -q` under pipefail can pass an instrumented binary on SIGPIPE.
  symbols=$(nm "$binary") || { echo "error: nm could not read $binary" >&2; exit 1; }
  if grep -q __llvm_profile <<< "$symbols"; then
    echo "error: $binary is coverage-instrumented" >&2
    exit 1
  fi
done
codesign --verify --deep --strict --verbose=2 "$app"
codesign --verify --strict --verbose=2 "$app/Contents/Helpers/tartelet"
help=$("$app/Contents/Helpers/tartelet" help)
echo "$help" | head -1
python3 -c 'import json,sys; reply=json.loads(sys.argv[1]); assert reply["ok"] is True and reply["exit"]==0 and "result" in reply and "error" not in reply' "$help"
echo "$app"
