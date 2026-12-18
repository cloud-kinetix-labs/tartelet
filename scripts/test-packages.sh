#!/bin/bash
# Runs the tests of every local Swift package that has a Tests directory.
set -euo pipefail
cd "$(dirname "$0")/.."
status=0
for package in Packages/*/; do
  [ -d "${package}Tests" ] || continue
  echo "Testing ${package%/}"
  swift test --package-path "$package" || status=1
done
exit "$status"
