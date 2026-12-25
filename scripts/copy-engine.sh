#!/usr/bin/env bash
# How the library in Engine was made: the original is downloaded, and names that nothing uses at run time are taken out.
# Run it again only to check that, or to move to a newer original. Needs llvm-strip and Python.
set -euo pipefail
COMMIT=8d4ab92f396139eecd02885a11525cb274c263cc
SHA256=663ad43bd7084c6db5ca8b63a37d9a283a7934cae35e498e81caaad7246189d8
cd "$(dirname "$0")/.."; OUT=.toolchain/original; NAME=libXToolCompilerEngine.dylib
mkdir -p $OUT/ours
curl -fsSL --retry 3 -o $OUT/engine.zip "https://raw.githubusercontent.com/cicada4ever/xtool-iOS-port/$COMMIT/Artifacts/compiler-engine/$NAME.zip"
echo "$SHA256  $OUT/engine.zip" | shasum -a 256 -c -
unzip -oq $OUT/engine.zip -d $OUT
cp $OUT/$NAME $OUT/ours/
"${STRIP:-llvm-strip}" -x $OUT/ours/$NAME
python3 scripts/check-engine.py $OUT/$NAME $OUT/ours/$NAME
rm -f Engine/$NAME.zip; (cd $OUT/ours && zip -9 -X -q "$OLDPWD/Engine/$NAME.zip" $NAME)
shasum -a 256 $OUT/ours/$NAME
