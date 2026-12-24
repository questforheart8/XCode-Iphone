#!/usr/bin/env bash
# Builds Xphone itself as an unsigned IPA. Needs a Mac with Xcode and XcodeGen.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/fetch-engine.sh
xcodegen generate --spec App/project.yml --project App
xcodebuild -project App/Xphone.xcodeproj -scheme Xphone -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO build
rm -rf .build/ipa && mkdir -p .build/ipa/Payload
cp -R .build/xcode/Build/Products/Release-iphoneos/Xphone.app .build/ipa/Payload/
(cd .build/ipa && zip -qry Xphone.ipa Payload)
echo "Built .build/ipa/Xphone.ipa"
