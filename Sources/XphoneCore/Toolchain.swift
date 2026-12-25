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
        // Swift also looks here by itself, but a clear path costs nothing.
        if sdk != nil { for path in frameworkSearchPaths { arguments += ["-Fsystem", path.path] } }
        // Swift's own C modules, such as SwiftShims, and clang's headers. See `noFolderSearch`.
        arguments += ["-I", swiftResources.appendingPathComponent("shims").path,
                      "-Xcc", "-isystem", "-Xcc", swiftResources.appendingPathComponent("clang/include").path]
        arguments += (Self.noFolderSearch + moduleMapArguments).flatMap { ["-Xcc", "-Xclang", "-Xcc", $0] }
        return arguments + extraSwiftFlags
    }

    /// Clang can also look for modules in the folders inside a search folder. It doesn't with Apple's SDK, so this is off
    /// everywhere: what works in the proof without that SDK then also works with it.
    static let noFolderSearch = ["-fno-modulemap-allow-subdirectory-search"]

    /// Names the SDK's modules that only that search would find.
    var moduleMapArguments: [String] {
        guard let include = sdk?.appendingPathComponent("usr/include"),
              let folders = try? FileManager.default.contentsOfDirectory(atPath: include.path) else { return [] }
        return folders.sorted().compactMap { folder in
            let map = include.appendingPathComponent(folder + "/module.modulemap")
            guard let text = try? String(contentsOf: map, encoding: .utf8), Self.modules(in: text).contains(where: { $0 != folder }) else { return nil }
            return "-fmodule-map-file=" + map.path
        }
    }

    /// The outermost modules of a module map.
    static func modules(in map: String) -> [String] {
        map.components(separatedBy: "\n").compactMap { line in
            guard let first = line.first, !first.isWhitespace else { return nil }
            let words = line.split(whereSeparator: { " \t[{".contains($0) }).map(String.init)
            guard let place = words.firstIndex(of: "module"), place + 1 < words.count, words[..<place].allSatisfy(["framework", "explicit"].contains) else { return nil }
            return words[place + 1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
    }
}
