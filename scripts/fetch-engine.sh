#!/usr/bin/env bash
# Downloads the compiler library that runs inside the app: Swift 6.3.2, clang and LLD, built for iPhone.
# It comes from https://github.com/cicada4ever/xtool-iOS-port (MIT), pinned to one version and checked.
set -euo pipefail
COMMIT=8d4ab92f396139eecd02885a11525cb274c263cc
SHA256=663ad43bd7084c6db5ca8b63a37d9a283a7934cae35e498e81caaad7246189d8
OUT="$(cd "$(dirname "$0")/.." && pwd)/.toolchain/engine"
ZIP="$OUT/engine.zip"
mkdir -p "$OUT"
sum() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
if [ ! -f "$ZIP" ] || [ "$(sum "$ZIP")" != "$SHA256" ]; then
  curl -fsSL --retry 3 -o "$ZIP" "https://raw.githubusercontent.com/cicada4ever/xtool-iOS-port/$COMMIT/Artifacts/compiler-engine/libXToolCompilerEngine.dylib.zip"
fi
[ "$(sum "$ZIP")" = "$SHA256" ] || { echo "error: the engine download doesn't match its checksum" >&2; exit 1; }
unzip -oq "$ZIP" -d "$OUT"
echo "Engine ready: $OUT/libXToolCompilerEngine.dylib"
