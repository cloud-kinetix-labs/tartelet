#!/bin/bash
# Installs the pinned SwiftLint and SwiftGen builds this repo's lint and codegen use.
# Xcode is selected by macos.xcode; XcodeGen is already on the macOS image.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

SWIFTLINT_VERSION="0.65.1"
SWIFTLINT_URL="https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/portable_swiftlint.zip"
SWIFTLINT_SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"

SWIFTGEN_VERSION="6.6.3"
SWIFTGEN_URL="https://github.com/SwiftGen/SwiftGen/releases/download/${SWIFTGEN_VERSION}/swiftgen-${SWIFTGEN_VERSION}.zip"
SWIFTGEN_SHA256="94391c1b5a845150284be69fa9499fb2600231ac8f6a3ea5da53a4b55ee174df"

workdir=$(mktemp -d /tmp/tartelet-base-install.XXXXXX)
trap 'rm -rf "$workdir"' EXIT

download_and_verify() {
  local url=$1 dest=$2 expected=$3 actual
  curl -fsSL "$url" -o "$dest"
  actual=$(shasum -a 256 "$dest" | awk '{print $1}')
  if [ "$actual" != "$expected" ]; then
    echo "error: checksum $actual is not the pinned $expected for $url" >&2
    exit 1
  fi
}

download_and_verify "$SWIFTLINT_URL" "$workdir/swiftlint.zip" "$SWIFTLINT_SHA256"
unzip -q -o "$workdir/swiftlint.zip" -d "$workdir/swiftlint"
install -m 755 "$workdir/swiftlint/swiftlint" /opt/homebrew/bin/swiftlint

download_and_verify "$SWIFTGEN_URL" "$workdir/swiftgen.zip" "$SWIFTGEN_SHA256"
unzip -q -o "$workdir/swiftgen.zip" -d "$workdir/swiftgen"
rm -rf /opt/homebrew/opt/swiftgen
mkdir -p /opt/homebrew/opt/swiftgen
cp -R "$workdir/swiftgen/bin" /opt/homebrew/opt/swiftgen/bin
ln -sfn /opt/homebrew/opt/swiftgen/bin/swiftgen /opt/homebrew/bin/swiftgen

swiftlint version
swiftgen --version
