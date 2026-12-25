#!/usr/bin/env bash
# Builds Xphone itself as an unsigned IPA. Needs a Mac with Xcode and XcodeGen.
# .toolchain/swift must be there: the "swift" folder that scripts/prepare-proof.sh makes on Linux.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f .toolchain/swift/iphoneos/Swift.swiftmodule/arm64-apple-ios.swiftmodule ] || { echo "error: .toolchain/swift is missing" >&2; exit 1; }
scripts/unpack-engine.sh
xcodegen generate --spec App/project.yml --project App
# SDK27 turns on the few parts that only Xcode 27.1 and later knows.
SDK=$(xcrun --sdk iphoneos --show-sdk-version); FLAGS='$(inherited)'
[ "$(printf '%s\n' 27.1 "$SDK" | sort -V | head -1)" != 27.1 ] || FLAGS+=' SDK27'
echo "iOS SDK $SDK"
xcodebuild -project App/Xphone.xcodeproj -scheme Xphone -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$FLAGS" build
APP=.build/xcode/Build/Products/Release-iphoneos/Xphone.app
for part in Xphone Assets.car Frameworks/libXToolCompilerEngine.dylib swift/shims/module.modulemap swift/clang/include/stddef.h \
  swift/iphoneos/Swift.swiftmodule/arm64-apple-ios.swiftmodule Licenses.txt NOTICE.md; do
  [ -f "$APP/$part" ] || { echo "error: the app lacks $part" >&2; exit 1; }
done
ID=$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")
[ "$ID" = com.xphone.HelloXphone ] || { echo "error: wrong bundle ID $ID" >&2; exit 1; }
rm -rf .build/ipa && mkdir -p .build/ipa/Payload
cp -R "$APP" .build/ipa/Payload/
(cd .build/ipa && zip -qry Xphone.ipa Payload)
echo "Built .build/ipa/Xphone.ipa"
