# Xphone

An app for iPhone and iPad that compiles iOS projects on the device itself and exports an unsigned IPA. Signing is done afterwards, in another app.

It has a project browser, a code editor, a terminal, and two-way syncing with GitHub. Claude Code can work on the repository, Xphone gets the code and compiles it, and errors, logs and edited code go back through GitHub.

## Status

- **Tested on Linux, with the same compiler version:** reading Xcode projects and XcodeGen's `project.yml`, locked package versions, SVG pictures and Icon Composer icons, editing asset catalogs and `project.yml`, showing and undoing changes, commit history, finding and renaming names, tidying indentation, debug settings, compiling and linking, packages, frameworks, extensions, the IPA, the terminal, and syncing against a stand-in for GitHub.
- **Written, never compiled or run:** the app's screens in `App/`, and the compiler running inside an app.
- **Never tried with Apple's real iOS SDK:** SwiftUI, asset colours, Dark Mode pictures, the accent colour, plural forms and Core Data.

## What it needs

- iOS 16 or later. Liquid Glass, builds that go on in the background and the build status above the tab bar need iOS 26. Dragging file tabs into another order needs iOS 27 and a build made with Xcode 27.
- The iOS 26.5 SDK, which can't be shared. Download `Xcode_26.5_Apple_silicon.xip` from Apple with your own account, and choose it in Xphone's settings. Xphone takes out only the SDK.
- A GitHub token, only for private repositories and for sending. It is kept in the keychain.

## What it can't build

Storyboards, xib files, SVG pictures with text, filters or patterns, Metal shaders, Core ML models, SwiftData and other code that needs Swift macros (`@Observable`, `@Entry` and `#Preview` do work), ready-made binary frameworks, and build scripts. Icon Composer icons become flat pictures, without the glass effect. Projects must be for iPhone or iPad.

## Layout

| Folder | What it is |
|---|---|
| `Sources/XphoneCore` | Projects, building, the SDK import, GitHub, the terminal |
| `Sources/xphone` | The same build as a command, for testing on a computer |
| `App` | The app's screens |
| `Examples` | `HelloXphone` (small UIKit app), `Everything` (package, framework, extension, C), `Showcase` (SwiftUI, Core Data, assets; needs the real SDK) |
| `Proof` | Hand-written UIKit declarations, so the first two examples need no Apple files |

## Test on Linux

Needs Swift 6.3.2 and LLVM's own `ld64.lld` (Ubuntu package `lld-18`).

```sh
swift test
SWIFT=$(dirname "$(readlink -f "$(command -v swiftc)")")
scripts/prepare-proof.sh "$SWIFT" .toolchain/proof
swift run xphone build --proof Examples/HelloXphone /tmp/hello "$SWIFT" /usr/lib/llvm-18/bin/ld64.lld .toolchain/proof
```

## Build Xphone itself

The "Build Xphone" GitHub action is started by hand. It makes Swift's module folder on Linux, builds the app on a Mac with Xcode 26.5 (or 27.2, if you choose it) and `scripts/build-app.sh`, and separately builds the examples against the real SDK with `scripts/check-sdk.sh`.

`codemagic.yaml` is a second way to build the app, with Xcode 27.2 on [Codemagic](https://codemagic.io). Start it by hand there: branch `main`, workflow "Xphone unsigned IPA".

See [docs/compiler-choice.md](docs/compiler-choice.md) for why this compiler was chosen.
