#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_BIN="$(mktemp -t trackpadmini-tests.XXXXXX)"
trap 'rm -f "$TMP_BIN"' EXIT

swiftc -O -parse-as-library \
  -o "$TMP_BIN" \
  "$ROOT/Sources/GestureRecognizer.swift" \
  "$ROOT/Tests/GestureRecognizerTests.swift"

"$TMP_BIN"
