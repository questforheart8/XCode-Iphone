import Foundation

/// The iOS SDK on the phone: importing it from Xcode, and preparing it for the compiler.
public struct SDKStore {
    /// The SDK version that matches the compiler. Swift can't read an SDK made for a newer Swift.
    public static let neededVersion = "26.5"
    static let swiftVersion = "6.3.2"
    /// Compiled one at a time, so the compiler's memory is freed in between.
    static let preparedModules = ["Swift", "Foundation", "UIKit", "SwiftUI"]

    let root: URL
    /// About what the SDK and the modules made from it take, with some room.
    var neededSpace: Int64 = 1_000_000_000
    /// Swift's resource folder, which comes with the app.
    let swiftResources: URL
    private let fm = FileManager.default

    public init(root: URL, swiftResources: URL) {
        self.root = root
        self.swiftResources = swiftResources
    }

    public enum Status: Equatable, Sendable { case missing, incomplete, needsPreparing, ready }

    private var sdk: URL { root.appendingPathComponent("iPhoneOS.sdk") }
    private var marker: URL { root.appendingPathComponent("prepared.txt") }
    private var moduleCache: URL { root.appendingPathComponent("ModuleCache") }
    /// Compiled modules contain full paths. iOS can move the app's folder in an update, so the path is part of this.
    private var markerText: String { "\(sdk.path)\n\(swiftResources.path)\n\(Self.neededVersion)" }

    public var status: Status {
        guard fm.fileExists(atPath: sdk.appendingPathComponent("SDKSettings.json").path) else { return .missing }
        guard Self.missingParts(in: root).isEmpty else { return .incomplete }
        return (try? String(contentsOf: marker, encoding: .utf8)) == markerText ? .ready : .needsPreparing
    }

    /// The parts of the SDK that every app needs but that aren't there, or are empty.
    static func missingParts(in root: URL) -> [String] {
        let fm = FileManager.default
        func isFilled(_ place: URL) -> Bool {
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: place.path, isDirectory: &isFolder) else { return false }
            if isFolder.boolValue { return (try? fm.contentsOfDirectory(atPath: place.path))?.isEmpty == false }
            return !isBroken(place)
        }
        return neededParts.filter { !isFilled(root.appendingPathComponent($0)) }.map { $0.replacingOccurrences(of: "iPhoneOS.sdk/", with: "") }
    }

    /// Whether a file is empty or has only the filler from Xcode's archive. Apple's SDK has no such files.
    private static func isBroken(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return true }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 32)) ?? Data()
        return CPIOReader.isFiller(head, size: max(head.count, 1)) || head.isEmpty
    }

    /// Everything in the SDK that is missing or can't be right. Reads the start of each file, so it takes a moment.
    private static func problems(in root: URL) throws -> [String] {
        let missing = missingParts(in: root)
        guard missing.isEmpty else { return missing }
        let sdk = root.appendingPathComponent("iPhoneOS.sdk")
        guard let names = FileManager.default.enumerator(atPath: sdk.path) else { return ["iPhoneOS.sdk"] }
        var broken: [String] = []
        while let name = names.nextObject() as? String {
            if names.fileAttributes?[.type] as? FileAttributeType == .typeRegular, isBroken(sdk.appendingPathComponent(name)) { broken.append(name) }
        }
        return broken.sorted()
    }

    static let neededParts = preparedModules.dropFirst().map { "iPhoneOS.sdk/System/Library/Frameworks/\($0).framework/Modules/\($0).swiftmodule" }
        + ["Swift", "_Concurrency", "_StringProcessing"].map { "iPhoneOS.sdk/usr/lib/swift/\($0).swiftmodule" }
        + ["iPhoneOS.sdk/System/Library/Frameworks/Foundation.framework/Modules/module.modulemap", "iPhoneOS.sdk/usr/lib/libSystem.tbd",
           "iPhoneOS.sdk/usr/lib/libobjc.tbd", "iPhoneOS.sdk/usr/include/sys/types.h",
           "iPhoneOS.sdk/usr/include/module.modulemap", "lib/libswiftCompatibility56.a"]

    public func layout() throws -> SDKLayout {
        for part in ["shims/module.modulemap", "clang/include/stddef.h",
                     "iphoneos/Swift.swiftmodule/arm64-apple-ios.swiftmodule"]
        where !fm.fileExists(atPath: swiftResources.appendingPathComponent(part).path) {
            throw BuildError.toolchainIncomplete("\(part) is missing from the app")
        }
        return SDKLayout(
            sdk: sdk, sdkVersion: try Self.version(of: sdk), swiftResources: swiftResources, moduleCache: moduleCache,
            moduleSearchPaths: [swiftResources.appendingPathComponent("iphoneos")],
            librarySearchPaths: [sdk.appendingPathComponent("usr/lib"), sdk.appendingPathComponent("usr/lib/swift"),
                                 root.appendingPathComponent("lib")],
            frameworkSearchPaths: ["Frameworks", "SubFrameworks"].map { sdk.appendingPathComponent("System/Library/" + $0) },
            extraSwiftFlags: ["-enable-cross-import-overlays"])
    }

    /// Imports the SDK from an Xcode `.xip`. An SDK that is already there stays until the new one is complete.
    public func importXcode(
        _ archive: URL, decompress: @escaping XcodeArchive.Decompress = XcodeArchive.systemDecompress,
        isCancelled: () -> Bool = { false }, progress: (Double) -> Void
    ) throws {
        let parent = root.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(root.lastPathComponent + ".importing")
        try? fm.removeItem(at: staging)  // Left over if iOS closed the app during an import.
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if let free = Self.freeSpace(at: parent), free < neededSpace { throw ArchiveError.noSpace(free: free, needed: neededSpace) }
        func check(_ settings: URL) throws {
            let version = try Self.version(settings: settings)
            guard version == Self.neededVersion else { throw ArchiveError.wrongSDK(found: version, needed: Self.neededVersion) }
        }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try XcodeArchive(archive, decompress: decompress)
                .extractSDK(to: staging, check: check, isCancelled: isCancelled, progress: progress)
            let missing = try Self.problems(in: staging)
            guard missing.isEmpty else { throw ArchiveError.incompleteSDK(missing) }
            if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
            try fm.moveItem(at: staging, to: root)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Compiles the SDK's main modules once, so later builds are quick and the slow part shows its progress.
    public func prepare(with compiler: Compiler, progress: (String) -> Void = { _ in }) throws {
        let missing = try Self.problems(in: root)
        guard missing.isEmpty else { throw ArchiveError.incompleteSDK(missing) }
        try? fm.removeItem(at: marker)
        try? fm.removeItem(at: moduleCache)
        try fm.createDirectory(at: moduleCache, withIntermediateDirectories: true)
        for (index, module) in Self.preparedModules.enumerated() {
            progress("Preparing \(module) (\(index + 1) of \(Self.preparedModules.count))")
            let result = try use(module, with: compiler)
            // Swift only warns when it can't find its own parts, which later code needs all the same.
            guard result.exitCode == 0, !result.log.contains("unable to perform implicit import") else {
                throw BuildError.notPrepared(module: module, log: result.log, found: "The SDK has \((try? frameworks().count) ?? 0) frameworks." + Self.starts(of: result.log))
            }
        }
        try Data(markerText.utf8).write(to: marker, options: .atomic)
    }

    /// The size and first line of the files that errors name, to see at once whether a file is wrong.
    static func starts(of log: String) -> String {
        var seen: [String] = []
        for line in log.split(separator: "\n") {
            guard line.hasPrefix("/"), let end = line.range(of: #":\d+:\d+: error:"#, options: .regularExpression) else { continue }
            let path = String(line[..<end.lowerBound])
            if !seen.contains(path) { seen.append(path) }
        }
        return seen.prefix(3).map { path in
            let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
            let start = String(decoding: data.prefix(60), as: UTF8.self).split(whereSeparator: \.isNewline).first ?? ""
            return "\n\((path as NSString).lastPathComponent): \(data.count) bytes, starts with \"\(start)\""
        }.joined()
    }

    /// Every framework in the SDK that code can import. For checks on a computer.
    public func frameworks() throws -> [String] {
        let folder = sdk.appendingPathComponent("System/Library/Frameworks")
        return try fm.contentsOfDirectory(atPath: folder.path).filter {
            $0.hasSuffix(".framework") && fm.fileExists(atPath: folder.appendingPathComponent($0 + "/Modules").path)
        }.map { String($0.dropLast(10)) }.sorted()
    }

    /// Compiles one import, which also makes the module for later.
    public func use(_ module: String, with compiler: Compiler) throws -> ToolResult {
        let layout = try layout()
        let source = root.appendingPathComponent("Prepare.swift")
        let object = root.appendingPathComponent("Prepare.o")
        defer { [source, object].forEach { try? fm.removeItem(at: $0) } }

        try Data("import \(module)\n".utf8).write(to: source)
        return try compiler.compileSwift(
            ["-c", source.path] + layout.swiftArguments(deploymentTarget: Project.defaultDeploymentTarget)
                + ["-parse-as-library", "-module-name", "XphonePrepare", "-o", object.path])
    }

    public func remove() throws { try fm.removeItem(at: root) }

    private static func freeSpace(at folder: URL) -> Int64? {
        #if canImport(Darwin)
        // The first one also counts what iOS can clear, but is 0 where the system doesn't know it.
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        return max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
        #else
        return ((try? FileManager.default.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize] as? NSNumber)?.int64Value
        #endif
    }

    private static func version(of sdk: URL) throws -> String { try version(settings: sdk.appendingPathComponent("SDKSettings.json")) }
    private static func version(settings: URL) throws -> String {
        struct Settings: Decodable { let Version: String }
        return try JSONDecoder().decode(
            Settings.self, from: Data(contentsOf: settings)).Version
    }
}
