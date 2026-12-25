#!/usr/bin/env bash
# Builds Xphone itself as an unsigned IPA. Needs only a Mac with Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/unpack-engine.sh
GEN=.toolchain/xcodegen/bin/xcodegen
if [ ! -x $GEN ]; then
  curl -fsSL --retry 3 -o .toolchain/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/download/2.44.1/xcodegen.zip
  echo "a2e905fb68446e9bb4008cdfe2e13e3f176d0cbcca828b71770f8e53fca91b73  .toolchain/xcodegen.zip" | shasum -a 256 -c -
  unzip -oq .toolchain/xcodegen.zip -d .toolchain
fi
$GEN generate --spec App/project.yml --project App
# SDK27 turns on the few parts that only Xcode 27.1 and later knows.
SDK=$(xcrun --sdk iphoneos --show-sdk-version); FLAGS='$(inherited)'
[ "$(printf '%s\n' 27.1 "$SDK" | sort -V | head -1)" != 27.1 ] || FLAGS+=' SDK27'
echo "iOS SDK $SDK"
xcodebuild -project App/Xphone.xcodeproj -scheme Xphone -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO "CURRENT_PROJECT_VERSION=$(TZ=UTC git log -1 --format=%cd --date=format-local:%y%m%d%H%M)" "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$FLAGS" build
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
