# The compiler library

Swift 6.3.2, clang and LLD 21 as one iOS library, which Xphone loads and calls as functions.

It is a copy of the ready-made library in [xtool-iOS-port](https://github.com/cicada4ever/xtool-iOS-port/tree/8d4ab92f396139eecd02885a11525cb274c263cc/Artifacts/compiler-engine) (MIT, version `clang-lld-swiftmodules-v6`). Its parts have their own licenses. All texts are in [Licenses.txt](../App/Licenses.txt).

**Changed on 2026-12-25:** the tables of local names were taken out, which makes it 29 MB smaller. The code is the same: `scripts/check-engine.py` compares it with the original, and `scripts/copy-engine.sh` repeats the change.

| File | SHA-256 |
|---|---|
| Original library | `5a5d08891aa712661eb602296e4d64acb41b67c0bbccb12c2cd9d9ab186aabfa` |
| This library | `2feb471e5f1453f5df7c2a442b19af64dcae55793b03f05e082f33b9cf36c774` |

What Xphone needs beyond that is done around the library, in `EmbeddedCompiler.swift` and `CrashGuard.swift`.

`swift-folder.tar.xz` holds Swift's standard library module for iPhone and clang's headers, which the library needs beside it. `scripts/prepare-proof.sh` makes it from Swift 6.3.2's open-source code, without Apple files.
