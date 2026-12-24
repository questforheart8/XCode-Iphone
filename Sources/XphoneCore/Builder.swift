import Foundation

/// Compiles a project, links it, and packs an unsigned IPA.
public struct Builder {
    public let compiler: Compiler
    public let layout: SDKLayout

    public init(compiler: Compiler, layout: SDKLayout) {
        self.compiler = compiler
        self.layout = layout
    }

    public struct Output {
        public let ipa: URL
        public let warnings: [Diagnostic]
    }

    public func build(_ project: Project, in work: URL, progress: (String) -> Void = { _ in }) throws -> Output {
        let fm = FileManager.default
        let app = work.appendingPathComponent("Payload/\(project.moduleName).app")
        let object = work.appendingPathComponent("\(project.moduleName).o")
        let executable = app.appendingPathComponent(project.moduleName)
        let ipa = work.appendingPathComponent("\(project.moduleName).ipa")
        let cache = work.appendingPathComponent("ModuleCache")

        // Remove earlier results first, so a failed build can't leave an old IPA behind.
        for old in [ipa, object, work.appendingPathComponent("Payload")] where fm.fileExists(atPath: old.path) {
            try fm.removeItem(at: old)
        }
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)

        progress("Compiling \(project.swiftFiles.count) Swift files")
        let compiled = try compiler.compileSwift(swiftArguments(project, object: object, cache: cache))
        let diagnostics = Diagnostic.parse(compiled.log)
        guard compiled.exitCode == 0, fm.fileExists(atPath: object.path) else {
            throw BuildError.compileFailed(diagnostics, log: compiled.log)
        }

        progress("Linking")
        let linked = try compiler.link(linkArguments(project, object: object, executable: executable))
        guard linked.exitCode == 0, fm.fileExists(atPath: executable.path) else {
            throw BuildError.linkFailed(linked.log)
        }
        try MachO.checkIOSExecutable(Data(contentsOf: executable, options: .mappedIfSafe))

        progress("Packing the IPA")
        for resource in project.resources {
            let destination = app.appendingPathComponent(resource.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: resource.source, to: destination)
        }
        try InfoPlist.data(for: project, sdkVersion: layout.sdkVersion)
            .write(to: app.appendingPathComponent("Info.plist"))
        try Data("APPL????".utf8).write(to: app.appendingPathComponent("PkgInfo"))

        try Zip.pack(folder: work.appendingPathComponent("Payload"), as: "Payload",
                     executables: [executable.lastPathComponent], to: ipa)
        return Output(ipa: ipa, warnings: diagnostics.filter { $0.severity == .warning })
    }

    func swiftArguments(_ project: Project, object: URL, cache: URL) -> [String] {
        var arguments = ["-c"] + project.swiftFiles.map(\.path)
        arguments += [
            "-target", "arm64-apple-ios\(project.deploymentTarget)",
            "-enable-objc-interop",
            "-Xllvm", "-aarch64-use-tbi",
            "-swift-version", "5",
            "-O",
            "-resource-dir", layout.swiftResources.path,
            "-module-cache-path", cache.path,
            "-module-name", project.moduleName,
            "-no-color-diagnostics", "-diagnostic-style", "llvm",
        ]
        if let sdk = layout.sdk {
            arguments += [
                "-sdk", sdk.path,
                "-target-sdk-version", layout.sdkVersion,
                "-disable-modules-validate-system-headers",
                "-Xcc", "-isysroot", "-Xcc", sdk.path,
            ]
        }
        for path in layout.moduleSearchPaths { arguments += ["-I", path.path] }
        if !project.hasMainFile { arguments.append("-parse-as-library") }
        return arguments + layout.extraSwiftFlags + ["-o", object.path]
    }

    func linkArguments(_ project: Project, object: URL, executable: URL) -> [String] {
        var arguments = [
            "-arch", "arm64",
            "-platform_version", "ios", project.deploymentTarget, layout.sdkVersion,
            "-e", "_main",
            "-dead_strip",
            "-no_adhoc_codesign",
            "-rpath", "/usr/lib/swift", "-rpath", "@executable_path/Frameworks",
        ]
        if let sdk = layout.sdk { arguments += ["-syslibroot", sdk.path] }
        for path in layout.librarySearchPaths { arguments += ["-L", path.path] }
        for path in layout.frameworkSearchPaths { arguments += ["-F", path.path] }
        // Other libraries and frameworks come from link hints that the compiler puts in the object file.
        return arguments + [object.path, "-lSystem", "-lobjc", "-o", executable.path]
    }
}
