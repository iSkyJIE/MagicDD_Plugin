#!/usr/bin/env bash
# Build and test the pure-Swift MagicDDCore package on Linux.
# Mirrors the core-linux CI job (Swift 5.10, ubuntu-24.04).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

swift build
swift test
