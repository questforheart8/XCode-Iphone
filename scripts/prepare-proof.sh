#!/usr/bin/env bash
# Builds Swift's standard library module for iPhone from Swift's own open-source code, with no Apple SDK.
# Usage: prepare-proof.sh <swift 6.3.2 bin folder> <output folder>
set -euo pipefail
BIN=$(cd "$1" && pwd); mkdir -p "$2"; OUT=$(cd "$2" && pwd)
HERE=$(cd "$(dirname "$0")/.." && pwd); LIB="$BIN/../lib/swift"; TAG=swift-6.3.2-RELEASE
"$BIN/swift-frontend" -version 2>&1 | grep -q 'Swift version 6\.3\.2 ' || { echo "error: Swift 6.3.2 is needed" >&2; exit 1; }

if [ ! -d "$OUT/src/stdlib" ]; then
  git clone -q --depth 1 --branch $TAG --filter=blob:none --sparse https://github.com/swiftlang/swift "$OUT/src"
  git -C "$OUT/src" sparse-checkout set stdlib utils
fi
mkdir -p "$OUT/gen" "$OUT/swift/iphoneos/Swift.swiftmodule"
cp -r "$LIB/shims" "$OUT/swift/"; mkdir -p "$OUT/swift/clang"; cp -rL "$LIB/clang/include" "$OUT/swift/clang/"
cp -r "$HERE/Proof/MiniUIKit" "$HERE/Proof/stubs" "$OUT/"

python3 - "$OUT/src" "$OUT/gen" "$OUT/flags" <<'PY'
import re, subprocess, sys
src, gen, out = sys.argv[1:]
core = src + '/stdlib/public/core/'
listing = open(core + 'CMakeLists.txt').read()
names = dict.fromkeys(re.findall(r'^\s*(?:EMBEDDED|NORMAL)\s+(\S+?\.swift(?:\.gyb)?)\s*(?:#.*)?$', listing, re.M))
files = [core + 'SIMDVector.swift']
for name in names:
    if name.endswith('.gyb'):
        target = f"{gen}/{name.split('/')[-1][:-4]}"
        subprocess.check_call([sys.executable, src + '/utils/gyb.py', '-DCMAKE_SIZEOF_VOID_P=8', core + name, '-o', target])
        files.append(target)
    else:
        files.append(core + name)
flags = []
for line in open(src + '/utils/availability-macros.def'):
    line = line.strip()
    if line and not line.startswith('#'):
        flags += ['-define-availability', line]
        if line.startswith('SwiftStdlib '):
            flags += ['-define-availability', line.replace('SwiftStdlib', 'StdlibDeploymentTarget', 1)]
for feature in '''Macros FreestandingMacros Extern BitwiseCopyable ValueGenerics AddressableParameters AddressableTypes
  AllowUnsafeAttribute NoncopyableGenerics2 SuppressedAssociatedTypes SE427NoInferenceOnExtension NonescapableTypes
  LifetimeDependence InoutLifetimeDependence LifetimeDependenceMutableAccessors'''.split():
    flags += ['-enable-experimental-feature', feature]
for name in 'ENABLE_VECTOR_TYPES ENABLE_UNICODE_DATA HAS_COMMANDLINE HAS_DLADDR HAS_DLSYM HAS_STDIN HAS_ENVIRON HAS_TYPE_PRINTING'.split():
    flags += ['-D', 'SWIFT_STDLIB_' + name]
flags += ['-D', 'SWIFT_ENABLE_REFLECTION', '-D', 'SWIFT_RUNTIME_OS_VERSIONING']
# Swift response files: one argument per line, quoted.
open(out, 'w').write('\n'.join(f'"{a}"' for a in files + flags))
PY

"$BIN/swift-frontend" -frontend -emit-module "@$OUT/flags" -target arm64-apple-ios16.0 -enable-objc-interop \
  -parse-stdlib -parse-as-library -nostdimport -module-name Swift -module-link-name swiftCore -swift-version 5 -Onone \
  -experimental-skip-non-inlinable-function-bodies -enable-library-evolution -enable-upcoming-feature MemberImportVisibility \
  -enable-experimental-concise-pound-file -strict-memory-safety -suppress-warnings \
  -disable-objc-attr-requires-foundation-module -disable-implicit-concurrency-module-import \
  -disable-implicit-string-processing-module-import -plugin-path "$LIB/host/plugins" \
  -group-info-path "$OUT/src/stdlib/public/core/GroupInfo.json" -resource-dir "$OUT/swift" \
  -module-cache-path "$OUT/cache" -o "$OUT/swift/iphoneos/Swift.swiftmodule/arm64-apple-ios.swiftmodule"
echo "Proof toolchain ready in $OUT"
