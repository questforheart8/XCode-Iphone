import Foundation

public struct ToolResult: Sendable {
    public let exitCode: Int32
    public let log: String
    public init(exitCode: Int32, log: String) {
        self.exitCode = exitCode
        self.log = log
    }
}

/// The Swift frontend and the Mach-O linker, however they are reached.
/// On iPhone they run inside the app (`EmbeddedCompiler`); on a computer they can be programs (`CommandLineCompiler`).
public protocol Compiler {
    /// `arguments` are `swift-frontend` arguments, without `-frontend`.
    func compileSwift(_ arguments: [String]) throws -> ToolResult
    /// `arguments` are clang's inner `-cc1` arguments, without `-cc1`.
    func compileC(_ arguments: [String]) throws -> ToolResult
    /// `arguments` are `ld64.lld` arguments, without the program name.
    func link(_ arguments: [String]) throws -> ToolResult
}

/// Where the iOS modules and link stubs are.
public struct SDKLayout: Sendable {
    /// `iPhoneOS.sdk`. Nil only for the proof, which uses hand-written declarations.
    public var sdk: URL?
    public var sdkVersion: String
    /// Swift's resource folder: `shims`, `clang/include` and `iphoneos`.
    public var swiftResources: URL
    /// Compiled SDK modules, kept between builds because making them takes minutes.
    public var moduleCache: URL
    public var moduleSearchPaths: [URL]
    public var librarySearchPaths: [URL]
    public var frameworkSearchPaths: [URL]
    public var extraSwiftFlags: [String]

    public init(sdk: URL?, sdkVersion: String, swiftResources: URL, moduleCache: URL, moduleSearchPaths: [URL] = [],
                librarySearchPaths: [URL] = [], frameworkSearchPaths: [URL] = [], extraSwiftFlags: [String] = []) {
        self.sdk = sdk
        self.sdkVersion = sdkVersion
        self.swiftResources = swiftResources
        self.moduleCache = moduleCache
        self.moduleSearchPaths = moduleSearchPaths
        self.librarySearchPaths = librarySearchPaths
        self.frameworkSearchPaths = frameworkSearchPaths
        self.extraSwiftFlags = extraSwiftFlags
    }

    /// Arguments that every Swift compile needs.
    func swiftArguments(deploymentTarget: String) -> [String] {
        var arguments = [
            "-target", "arm64-apple-ios\(deploymentTarget)",
            "-enable-objc-interop",
            "-Xllvm", "-aarch64-use-tbi",
            "-swift-version", "5",
            "-O",
            "-resource-dir", swiftResources.path,
            "-module-cache-path", moduleCache.path,
            "-no-color-diagnostics", "-diagnostic-style", "llvm",
        ]
        if let sdk {
            arguments += [
                "-sdk", sdk.path,
                "-target-sdk-version", sdkVersion, "-target-sdk-name", "iphoneos\(sdkVersion)",
                "-disable-modules-validate-system-headers",
                "-Xcc", "-isysroot", "-Xcc", sdk.path,
            ]
        }
        for path in moduleSearchPaths { arguments += ["-I", path.path] }
        return arguments + extraSwiftFlags
    }
}
