#!/bin/bash
# Runs the tests of every local Swift package that has a Tests directory.
set -euo pipefail
cd "$(dirname "$0")/.."
status=0
for package in Packages/*/; do
  [ -d "${package}Tests" ] || continue
  echo "Testing ${package%/}"
  case "$package" in
    Packages/Control/|Packages/Settings/)
      ruby scripts/check-test-leftovers.rb swift test --package-path "$package" || status=1 ;;
    *) swift test --package-path "$package" || status=1 ;;
  esac
done
exit "$status"
