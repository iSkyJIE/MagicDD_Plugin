#!/usr/bin/env bash
# Build MagicDDCore (pure Swift, no host) and run its tests.
# Works on Linux and macOS wherever the Swift toolchain is installed:
#   bash scripts/build-core-linux.sh
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v swift >/dev/null 2>&1; then
  echo "error: 'swift' not found. Install the Swift toolchain first:" >&2
  echo "  https://www.swift.org/install/" >&2
  exit 1
fi

swift --version
swift build
swift test
