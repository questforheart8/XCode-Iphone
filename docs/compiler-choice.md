# Which compiler runs on the phone

**Choice:** Swift 6.3.2 with clang and LLD 21, built as one iOS library (`libXToolCompilerEngine.dylib`) and called as functions inside the app. iOS doesn't let an app start other programs, so running `swiftc` as a program isn't possible.

The library comes from [xtool-iOS-port](https://github.com/cicada4ever/xtool-iOS-port), which is MIT licensed and has the build scripts. A copy is in `Engine`, whose README says what was changed.

## What was checked in the library

- It is an arm64 iOS library with a minimum of iOS 16.
- It uses only system libraries: libobjc, libSystem, libc++, libswiftCore and libswiftDarwin.
- It exports functions for the Swift frontend, clang and the linker.
- It has Swift's iOS linking block removed. The `ld64.lld` in Swift's own Linux download refuses to link for iOS.

It has not been run on an iPhone yet by this project.

## Building it from source

`scripts/build-engine.sh` makes the same library from Swift's own source code with the recipe of xtool-iOS-port, everything pinned to exact commits. The action "Build the compiler from source" runs it on GitHub's Mac, only when started by hand. So far only getting and patching the sources has been tried. Compiling them has not.

## Others that were looked at

| Project | Swift | License | Why not |
|---|---|---|---|
| [Nyxian](https://github.com/emexlab/Nyxian) | Yes | Mostly AGPL-3.0, with EPSL and MIT parts | Copying it would put this app under the AGPL. It also needs a signing certificate, because it runs the apps it builds. |
| [ios-compiler](https://github.com/mezyqq/ios-compiler) | No | GPL-3.0 | No Swift. |
| [PocketForge](https://github.com/bakr0x/PocketForge) | Planned | None stated | No license to reuse it, and its Swift compiler isn't proven. |

## Known limits

- The Apple iOS SDK can't be in this repository. Each person has to bring it from their own Xcode download.
- After a serious error inside the compiler, the app must be reopened before the next build. Running out of memory still closes the app.
- Regex literals such as `/a+/`, and macros other than the ones Xphone replaces, need a compiler built with other settings.
- After some linker failures, the app must be reopened before it can link again.
