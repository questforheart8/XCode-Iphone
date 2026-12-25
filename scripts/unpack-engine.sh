#!/usr/bin/env bash
# Unpacks the compiler library that runs inside the app, and checks that it is the right one. Nothing is downloaded.
set -euo pipefail
SHA256=2feb471e5f1453f5df7c2a442b19af64dcae55793b03f05e082f33b9cf36c774
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; OUT="$ROOT/.toolchain/engine"; FILE="$OUT/libXToolCompilerEngine.dylib"
mkdir -p "$OUT"
unzip -oq "$ROOT/Engine/libXToolCompilerEngine.dylib.zip" -d "$OUT"
sum() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
[ "$(sum "$FILE")" = "$SHA256" ] || { echo "error: the compiler library doesn't match its checksum" >&2; exit 1; }
echo "Engine ready: $FILE"
