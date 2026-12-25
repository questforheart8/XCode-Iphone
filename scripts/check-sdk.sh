#!/usr/bin/env bash
# Builds the example projects against Apple's real iOS SDK, with the same code as the app and only the files that the
# iPhone has. Needs a Mac with Xcode 26.5. This is the only check of SwiftUI, asset colours and Core Data without an iPhone.
# Usage: check-sdk.sh engine       uses the compiler library that is in the app. Needs an Apple silicon Mac.
#        check-sdk.sh <ld64.lld>   uses Swift's own download and LLVM's linker, for Intel Macs. Apple's build of the
#                                  same version refuses modules made by Swift's.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${DEVELOPER_DIR:=$(xcode-select -p)}"; export DEVELOPER_DIR
LLD=$1; OUT="$PWD/.build/check"; TAG=swift-6.3.2-RELEASE
mkdir -p "$OUT"
scripts/unpack-engine.sh
if [ "$LLD" = engine ]; then
  # The library is made for iOS. With another label and an ad hoc signature, the same code also runs on a Mac.
  export XPHONE_ENGINE="$OUT/engine.dylib"; BIN=none
  xcrun vtool -set-build-version macos 13.0 26.5 -replace -output "$XPHONE_ENGINE" .toolchain/engine/libXToolCompilerEngine.dylib
  codesign -f -s - "$XPHONE_ENGINE"
else
  if [ ! -d "$OUT/swift" ]; then
    curl -fsSL --retry 3 -o "$OUT/swift.pkg" "https://download.swift.org/swift-6.3.2-release/xcode/$TAG/$TAG-osx.pkg"
    pkgutil --check-signature "$OUT/swift.pkg"
    pkgutil --expand-full "$OUT/swift.pkg" "$OUT/swift"
  fi
  BIN=$(dirname "$(find "$OUT/swift" -path '*/usr/bin/swift-frontend' | head -1)")
  "$BIN/swift-frontend" -version 2>&1 | grep 'Swift version 6\.3\.2 '
fi
# The iPhone's disk minds capitals, unlike a Mac's.
DISK=/Volumes/XphoneCheck
if [ ! -d "$DISK" ]; then
  hdiutil create -quiet -size 40g -type SPARSE -fs 'Case-sensitive APFS' -volname XphoneCheck "$OUT/check"
  hdiutil attach -quiet -nobrowse "$OUT/check.sparseimage"
fi
TOOLS="$DISK/Application Support/Xphone"  # The app's folder has a space in its name too.
SDK="$(cd "$(xcrun --sdk iphoneos --show-sdk-path)" && pwd -P)"
rm -rf "$TOOLS" && mkdir -p "$TOOLS" && cp -R .toolchain/swift "$TOOLS/swift"
swift build --product xphone
X=.build/debug/xphone; FAILED=0
[ -f "$OUT/test.xip" ] || python3 scripts/make-test-xip.py "$(cd "$(xcode-select -p)/../.." && pwd -P)" "$OUT/test.xip"
rm -rf "$OUT/new" && mkdir -p "$OUT/new"
"$X" new SwiftUI NewSwiftUI "$OUT/new"; "$X" new UIKit NewUIKit "$OUT/new"
# The same example as in the proof, but with Apple's UIKit instead of the hand-written one, and with Objective-C.
cp -R Examples/Everything "$OUT/new/Everything"; APP="$OUT/new/Everything/App"
cat > "$APP/App.swift" <<'CODE'
import SwiftUI
import UIKit
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: Text("\(useAll())"))
        if #available(iOS 26, *) { window.rootViewController?.view.cornerConfiguration = .capsule() }
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
CODE
cat > "$APP/main.swift" <<'CODE'
import UIKit
_ = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
CODE
cat > "$APP/Old.m" <<'CODE'
@import WebKit;
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
@interface Old : NSObject
@end
@implementation Old
+ (NSString *)name { if (@available(iOS 26.0, *)) { return @"new"; } return [NSString stringWithFormat:@"%d", CC_SHA256_DIGEST_LENGTH]; }
@end
CODE
printf '#include <string>\n#include <vector>\nint letters() { std::vector<std::string> all{"a"}; return (int)all.size(); }\n' > "$APP/Text.cpp"

"$X" chain "$OUT/test.xip" "$BIN" "$LLD" "$TOOLS" "$DISK/work" "$OUT/new/NewSwiftUI" "$OUT/new/NewUIKit" Examples/Showcase Examples/Broad "$OUT/new/Everything" || FAILED=1
echo "== The imported SDK beside Apple's"
diff -rq --no-dereference "$SDK" "$TOOLS/sdk/iPhoneOS.sdk" | grep -v 'Only in .*/usr/share: \|Only in .*/usr: share$' | tee "$OUT/differences" | head -40 || true
[ ! -s "$OUT/differences" ] || FAILED=1
for app in "$DISK"/work/*/Payload/*.app; do
  echo "$(basename "$app"): $(xcrun vtool -show-build "$app/$(plutil -extract CFBundleExecutable raw "$app/Info.plist")" | grep -E 'platform|minos' | xargs)"
  plutil -lint -s "$app/Info.plist" || FAILED=1
done
[ -n "${QUICK:-}" ] || "$X" frameworks "$BIN" "$LLD" "$TOOLS"
exit $FAILED
