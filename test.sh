#!/usr/bin/env bash
# Checks for the history, the editor's export and naming. Opens no windows.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/snipper-tests.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
SOURCES=()
for file in "$ROOT"/Sources/Snipper/*.swift; do
  [ "$(basename "$file")" = main.swift ] || SOURCES+=("$file")
done
swiftc -swift-version 5 "${SOURCES[@]}" "$ROOT/Tests/CoreTests.swift" -o "$OUT/tests"
"$OUT/tests"
