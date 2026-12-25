#!/usr/bin/env bash
# Builds the compiler library from Swift's own source code, in place of the ready-made one that fetch-engine.sh gets.
# Needs a Mac with Xcode 26.5, tens of GB of space and `brew install cmake ninja llvm@21 ccache`. Takes hours.
# The recipe is https://github.com/cicada4ever/xtool-iOS-port (MIT). All sources are pinned to one commit each.
# Usage: build-engine.sh [prepare|build]. `prepare` only gets and patches the sources, and works on Linux too.
set -euo pipefail
RECIPE=8d4ab92f396139eecd02885a11525cb274c263cc
SWIFT=cd8d8ad0019e4e291906b311e0d25d7039cddc9c
LLVM=4e6cdf5caf79efbe1fab78387437ad6372c4b8df
CMARK=924936d0427cb25a61169739a7660230bffa6ea6
OUT="$(cd "$(dirname "$0")/.." && pwd)/.toolchain/engine-source"
RECIPE_DIR="$OUT/recipe"; export XTOOL_COMPILER_WORK="$OUT/work"
JOBS="${JOBS:-$( (sysctl -n hw.ncpu || nproc) 2>/dev/null)}"

# Gets exactly one commit. Git checks the content against it.
get() {
  [ "$(git -C "$3" rev-parse HEAD 2>/dev/null)" = "$2" ] && return
  git init -q "$3"
  git -C "$3" fetch -q --depth 1 "https://github.com/$1" "$2"
  git -C "$3" checkout -q --detach "$2"
}
get cicada4ever/xtool-iOS-port $RECIPE "$RECIPE_DIR"
get swiftlang/swift $SWIFT "$XTOOL_COMPILER_WORK/src/swift"
get swiftlang/swift-cmark $CMARK "$XTOOL_COMPILER_WORK/src/cmark"
cd "$RECIPE_DIR"
for part in ios-sources sdk-macro-declarations sdk-macro-interface; do bash "scripts/patch-mobile-compiler-$part.sh"; done
[ "${1:-build}" = prepare ] && exit
get swiftlang/llvm-project $LLVM "$XTOOL_COMPILER_WORK/src/llvm-project"

export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
APPLE="$DEVELOPER_DIR"; [ -d "$APPLE/Platforms" ] || APPLE="$DEVELOPER_DIR/Contents/Developer"
export PATH="$APPLE/Toolchains/XcodeDefault.xctoolchain/usr/bin:$(brew --prefix llvm@21)/bin:$PATH"
swiftc --version 2>&1 | grep -q 'Swift version 6\.3\.2 ' || { echo "error: Xcode 26.5 is needed, for Swift 6.3.2" >&2; exit 1; }
mkdir -p "$OUT/apple"; ln -sfn "$APPLE" "$OUT/apple/Developer"
export DARWIN_SDK_ROOT="$OUT/apple" XTOOL_COMPILER_JOBS="$JOBS"
export CMAKE_C_COMPILER_LAUNCHER=ccache CMAKE_CXX_COMPILER_LAUNCHER=ccache

# Two small generators that must come from the same source as the compiler. They run on the Mac itself.
if [ ! -x "$OUT/host/bin/clang-tblgen" ]; then
  cmake -S "$XTOOL_COMPILER_WORK/src/llvm-project/llvm" -B "$OUT/host" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DLLVM_ENABLE_PROJECTS=clang -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_INCLUDE_TESTS=OFF -DLLVM_ENABLE_ZSTD=OFF
  cmake --build "$OUT/host" --target llvm-tblgen clang-tblgen -- -j "$JOBS"
fi
export PATH="$OUT/host/bin:$PATH"
# LLD is used as a library, and its programs can't be set up for iOS.
grep -q LLD_BUILD_TOOLS scripts/build-mobile-compiler-engine.sh ||
  perl -pi -e 's/^(\s*)(-DBUILD_TESTING=OFF \\)$/$1$2\n$1-DLLD_BUILD_TOOLS=OFF \\/' scripts/build-mobile-compiler-engine.sh
[ -f "$XTOOL_COMPILER_WORK/build-ios/build.ninja" ] || bash scripts/run-mobile-compiler-engine.sh configure
bash scripts/run-mobile-compiler-engine.sh build

MADE="$XTOOL_COMPILER_WORK/package/libXToolCompilerEngine.dylib"
for name in xtool_swift_frontend_run xtool_clang_frontend_run xtool_lld_macho_run; do
  nm -gU "$MADE" | grep -q "_$name\$" || { echo "error: the library lacks $name" >&2; exit 1; }
done
xcrun vtool -show-build "$MADE" | grep -E 'platform|minos'
otool -L "$MADE"
shasum -a 256 "$MADE"
