# Xphone

An iPhone app that compiles Swift projects on the phone and exports an unsigned IPA. Signing is done afterwards, in another app.

## Status

- **Works, tested on Linux:** reading a project, compiling Swift for iPhone, linking, and packing the IPA.
- **Written, not compiled or run yet:** the iPhone app in `App/`, and calling the compiler inside it.
- **Missing:** getting the iOS SDK onto the phone. Until then the app can't build SwiftUI or UIKit projects.

Only Swift files are compiled. C, Objective-C and Metal files stop the build with a message. Asset catalogs, storyboards and Core Data models are left out with a warning. Xcode project settings and Swift packages aren't read.

## Layout

| Folder | What it is |
|---|---|
| `Sources/XphoneCore` | Project reading, compiling, linking, IPA packing |
| `Sources/xphone` | The same build as a command, for testing on a computer |
| `App` | The iPhone app |
| `Examples/HelloXphone` | A small UIKit app used as the proof |
| `Proof` | Hand-written UIKit declarations, so the proof needs no Apple files |

## Run the proof on Linux

Needs Swift 6.3.2 and LLVM's own `ld64.lld` (Ubuntu package `lld`).

```sh
swift test
SWIFT=$(dirname "$(readlink -f "$(command -v swiftc)")")
scripts/prepare-proof.sh "$SWIFT" .toolchain/proof
swift run xphone --proof Examples/HelloXphone /tmp/hello "$SWIFT/swift-frontend" /usr/lib/llvm-18/bin/ld64.lld .toolchain/proof
```

## Build the iPhone app

On a Mac with Xcode and XcodeGen, run `scripts/build-app.sh`. The same script runs from the "Build Xphone" GitHub action, started by hand.

See [docs/compiler-choice.md](docs/compiler-choice.md) for why this compiler was chosen.
