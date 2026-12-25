# Third-party software

- **xtool-iOS-port**: MIT, Copyright (c) 2024 Kabir Oberai. The compiler library in `Engine`, changed as described there. The Xcode importer in `XcodeArchive.swift` follows its importer.
- **Swift**: Apache 2.0 with Runtime Library Exception. Inside the compiler library. The app also carries Swift's headers and its standard library module, made by `scripts/prepare-proof.sh` from Swift's source.
- **swift-cmark**: BSD 2-Clause and MIT parts. Inside the compiler library.
- **LLVM, clang and LLD**: Apache 2.0 with LLVM Exceptions. Inside the compiler library. The app also carries clang's headers.

The full texts are in `App/Licenses.txt`, which the app shows under Settings, Licenses.

No Apple SDK files are stored here. `Proof/MiniUIKit` and `Proof/stubs` are hand-written or generated from this project's own code.
