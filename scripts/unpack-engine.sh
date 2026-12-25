#!/usr/bin/env bash
# Unpacks the compiler library and Swift's module folder, which go into the app, and checks that they are the right ones. Nothing is downloaded.
set -euo pipefail
SWIFT_SHA256=67b4c2e8baea3d2f68d4b5fef3bcc832f0ee306a464c694b87a4e816aac90338
SHA256=2feb471e5f1453f5df7c2a442b19af64dcae55793b03f05e082f33b9cf36c774
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; OUT="$ROOT/.toolchain/engine"; FILE="$OUT/libXToolCompilerEngine.dylib"
mkdir -p "$OUT"
unzip -oq "$ROOT/Engine/libXToolCompilerEngine.dylib.zip" -d "$OUT"
sum() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
[ "$(sum "$FILE")" = "$SHA256" ] || { echo "error: the compiler library doesn't match its checksum" >&2; exit 1; }
if [ ! -d "$ROOT/.toolchain/swift" ]; then
  [ "$(sum "$ROOT/Engine/swift-folder.tar.xz")" = "$SWIFT_SHA256" ] || { echo "error: the Swift folder doesn't match its checksum" >&2; exit 1; }
  tar -xJf "$ROOT/Engine/swift-folder.tar.xz" -C "$ROOT/.toolchain"
fi
echo "Engine ready: $FILE"
