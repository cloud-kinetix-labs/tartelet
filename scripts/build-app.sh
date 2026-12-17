#!/bin/bash
# Builds a signed Release Tartelet.app with the embedded `tartelet` command, then verifies both signatures
# and that the command answers `help` from inside the bundle. Prints the app's path last.
#
# Usage: scripts/build-app.sh [derived-data-dir] [extra xcodebuild settings...]
#
# The signature is ad hoc: no Developer ID identity is available to CI or to the preview Macs. An ad hoc
# signature cannot carry the app's team-prefixed keychain-access-groups entitlement, and the app's code
# never asks for an access group, so the entitlements are dropped, as every preview build has done.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${1:-${TMPDIR:-/tmp}/tartelet-build}"
if [ $# -gt 0 ]; then shift; fi

mkdir -p "$derived"
log="$derived/build.log"
xcodegen generate --quiet
if ! xcodebuild -project Tartelet.xcodeproj -scheme Tartelet -configuration Release -derivedDataPath "$derived" \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  "$@" build > "$log" 2>&1; then
  grep -E 'error:' "$log" | head -40 >&2
  tail -5 "$log" >&2
  exit 1
fi
echo "BUILD SUCCEEDED (log: $log)"
app="$derived/Build/Products/Release/Tartelet.app"
[ -x "$app/Contents/MacOS/Tartelet" ] || { echo "error: no app at $app" >&2; exit 1; }

codesign --verify --deep --strict --verbose=2 "$app"
codesign --verify --strict --verbose=2 "$app/Contents/Helpers/tartelet"
"$app/Contents/Helpers/tartelet" help | head -1
echo "$app"
