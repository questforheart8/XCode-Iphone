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
/// On iPhone they run inside the app (`EmbeddedCompiler`); on a computer they are programs (`CommandLineCompiler`).
public protocol Compiler {
    /// `arguments` are `swift-frontend` arguments, without `-frontend`.
    func compileSwift(_ arguments: [String]) throws -> ToolResult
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
    public var moduleSearchPaths: [URL]
    public var librarySearchPaths: [URL]
    public var frameworkSearchPaths: [URL]
    public var extraSwiftFlags: [String]

    public init(sdk: URL?, sdkVersion: String, swiftResources: URL, moduleSearchPaths: [URL] = [],
                librarySearchPaths: [URL] = [], frameworkSearchPaths: [URL] = [], extraSwiftFlags: [String] = []) {
        self.sdk = sdk
        self.sdkVersion = sdkVersion
        self.swiftResources = swiftResources
        self.moduleSearchPaths = moduleSearchPaths
        self.librarySearchPaths = librarySearchPaths
        self.frameworkSearchPaths = frameworkSearchPaths
        self.extraSwiftFlags = extraSwiftFlags
    }

    /// Reads a prepared toolchain folder: `iPhoneOS.sdk` and `swift` side by side.
    public static func prepared(at root: URL) throws -> SDKLayout {
        let sdk = root.appendingPathComponent("iPhoneOS.sdk")
        let swift = root.appendingPathComponent("swift")
        let fm = FileManager.default
        for needed in [sdk.appendingPathComponent("SDKSettings.json"), swift.appendingPathComponent("shims"),
                       swift.appendingPathComponent("clang/include"), swift.appendingPathComponent("iphoneos")]
        where !fm.fileExists(atPath: needed.path) {
            throw BuildError.toolchainIncomplete("\(needed.lastPathComponent) is missing")
        }
        struct Settings: Decodable { let Version: String }
        let settings = try JSONDecoder().decode(
            Settings.self, from: Data(contentsOf: sdk.appendingPathComponent("SDKSettings.json")))
        return SDKLayout(
            sdk: sdk, sdkVersion: settings.Version, swiftResources: swift,
            moduleSearchPaths: [swift.appendingPathComponent("iphoneos")],
            librarySearchPaths: [sdk.appendingPathComponent("usr/lib/swift"), swift.appendingPathComponent("iphoneos")],
            frameworkSearchPaths: [sdk.appendingPathComponent("System/Library/Frameworks")],
            extraSwiftFlags: ["-enable-cross-import-overlays"])
    }
}
