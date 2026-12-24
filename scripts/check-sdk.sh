#!/usr/bin/env bash
# Builds the example projects against Apple's real iOS SDK, with the same code as the app. Needs a Mac with Xcode 26.5
# and LLVM's ld64.lld. This is the only check of SwiftUI, asset colours and Core Data without an iPhone.
# It uses Swift's own download, like the app: Apple's build of the same version refuses modules made by it.
# Usage: check-sdk.sh <ld64.lld>
set -euo pipefail
cd "$(dirname "$0")/.."
LLD=$1; OUT="$PWD/.build/check"; TAG=swift-6.3.2-RELEASE
mkdir -p "$OUT"
if [ ! -d "$OUT/swift" ]; then
  curl -fsSL --retry 3 -o "$OUT/swift.pkg" "https://download.swift.org/swift-6.3.2-release/xcode/$TAG/$TAG-osx.pkg"
  pkgutil --check-signature "$OUT/swift.pkg"
  pkgutil --expand-full "$OUT/swift.pkg" "$OUT/swift"
fi
BIN=$(dirname "$(find "$OUT/swift" -path '*/usr/bin/swift-frontend' | head -1)")
"$BIN/swift-frontend" -version 2>&1 | grep 'Swift version 6\.3\.2 '
mkdir -p "$OUT/tools/sdk/lib"
[ -e "$OUT/tools/swift" ] || cp -R .toolchain/swift "$OUT/tools/swift"
[ -e "$OUT/tools/sdk/iPhoneOS.sdk" ] || cp -R "$(cd "$(xcrun --sdk iphoneos --show-sdk-path)" && pwd -P)" "$OUT/tools/sdk/iPhoneOS.sdk"
cp "$(dirname "$(xcrun -f swift-frontend)")"/../lib/swift/iphoneos/libswiftCompatibility*.a "$OUT/tools/sdk/lib/"
swift build --product xphone
X=.build/debug/xphone; FAILED=0
"$X" prepare "$BIN" "$LLD" "$OUT/tools"
rm -rf "$OUT/new" && mkdir -p "$OUT/new"
"$X" new SwiftUI NewSwiftUI "$OUT/new"; "$X" new UIKit NewUIKit "$OUT/new"
for project in Examples/HelloXphone Examples/Everything Examples/Showcase "$OUT/new/NewSwiftUI" "$OUT/new/NewUIKit"; do
  echo "== $project"; name=$(basename "$project")
  if "$X" build "$project" "$OUT/work/$name" "$BIN" "$LLD" "$OUT/tools"; then
    app=$(echo "$OUT/work/$name"/Payload/*.app)
    xcrun vtool -show-build "$app/$(plutil -extract CFBundleExecutable raw "$app/Info.plist")" | grep -E 'platform|minos'
  else FAILED=1; fi
done
exit $FAILED
