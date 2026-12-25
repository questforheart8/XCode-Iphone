import Foundation

/// Compiles a project, links it, and packs an unsigned IPA.
public struct Builder {
    let compiler: Compiler
    let layout: SDKLayout
    /// Makes a square PNG of the given size. The app passes one in, because it needs UIKit.
    let resizeIcon: ((URL, Int) -> Data?)?

    /// Makes a PNG of a PDF at some scale, or of another picture in its own size. Also from the app.
    let draw: ((URL, Int?) -> Data?)?

    public init(compiler: Compiler, layout: SDKLayout, resizeIcon: ((URL, Int) -> Data?)? = nil, draw: ((URL, Int?) -> Data?)? = nil) {
        self.compiler = compiler
        self.layout = layout
        self.draw = draw
        self.resizeIcon = resizeIcon
    }

    public struct Output: Sendable {
        public let ipa: URL
        /// Warnings from the compiler. The project's own warnings are in `Project.warnings`.
        public let diagnostics: [Diagnostic]
        public let log: String
    }

    /// State shared by the steps of one build.
    private final class Run {
        let work: URL, isCancelled: () -> Bool, progress: (String) -> Void
        var log = "", diagnostics: [Diagnostic] = []
        /// Compiled libraries, and the folders and flags that let other code import them.
        var libraryObjects: [URL] = [], clangImports: [String] = [], swiftImports: [String] = []
        var libraryFrameworks: [String] = [], needsCxx = false
        init(_ work: URL, _ isCancelled: @escaping () -> Bool, _ progress: @escaping (String) -> Void) {
            (self.work, self.isCancelled, self.progress) = (work, isCancelled, progress)
        }

        func step(_ name: String) throws {
            if isCancelled() { throw CancellationError() }
            progress(name)
            log += "== \(name)\n"
        }
    }

    public func build(
        _ project: Project, in work: URL, isCancelled: @escaping () -> Bool = { false }, progress: @escaping (String) -> Void = { _ in }
    ) throws -> Output {
        for part in [project] + project.extensions {
            if let problem = part.settingsProblem { throw BuildError.invalidSettings(problem) }
        }
        let fm = FileManager.default
        let app = work.appendingPathComponent("Payload/\(project.moduleName).app")
        let ipa = work.appendingPathComponent("\(project.moduleName).ipa")

        // Remove earlier results first, so a failed build can't leave an old IPA behind.
        if fm.fileExists(atPath: work.path) { try fm.removeItem(at: work) }
        for folder in [app, layout.moduleCache] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }

        let run = Run(work, isCancelled, progress)
        for library in project.libraries { try compile(library: library, run) }
        try make(project, at: app, run)
        for part in project.extensions {
            try make(part, at: app.appendingPathComponent("PlugIns/\(part.moduleName).appex"), run)
        }

        try run.step("Packing the IPA")
        try Zip.pack(folder: work.appendingPathComponent("Payload"), as: "Payload",
                     executables: Set(([project] + project.extensions).map(\.moduleName)), to: ipa)
        return Output(ipa: ipa, diagnostics: run.diagnostics, log: run.log)
    }

    // MARK: Compiling

    private func compile(library: Project, _ run: Run) throws {
        let modules = run.work.appendingPathComponent("Modules")
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        if let headers = library.publicHeaders {
            run.clangImports += ["-I", headers.path]
            // Swift can import C code only through a module map. Packages without one get the usual one.
            if !FileManager.default.fileExists(atPath: headers.appendingPathComponent("module.modulemap").path) {
                let map = modules.appendingPathComponent(library.moduleName + ".modulemap")
                try Data("module \(library.moduleName) {\n  umbrella \(AssetSymbols.quoted(headers.path))\n  export *\n}\n".utf8).write(to: map)
                run.clangImports.append("-fmodule-map-file=" + map.path)
            }
        }
        run.libraryObjects += try compile(library, run)
        run.libraryFrameworks += library.frameworks
        if !library.swiftFiles.isEmpty, run.swiftImports.isEmpty { run.swiftImports = ["-I", modules.path] }
        if usesCxx(library) { run.needsCxx = true }
    }

    /// Compiles one target's own files, and returns the object files.
    private func compile(_ project: Project, _ run: Run) throws -> [URL] {
        let fm = FileManager.default, objects = run.work.appendingPathComponent("Objects/\(project.moduleName)")
        try fm.createDirectory(at: objects, withIntermediateDirectories: true)
        var made: [URL] = [], originals: [String: String] = [:]

        func compile(_ step: String, to object: URL, _ tool: () throws -> ToolResult) throws {
            try run.step(step)
            let result = try tool()
            // Messages should name the person's file, not the copy that was compiled.
            let log = originals.reduce(result.log) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
            run.log += log
            run.diagnostics += Diagnostic.parse(log)
            guard result.exitCode == 0, fm.fileExists(atPath: object.path) else {
                throw BuildError.compileFailed(run.diagnostics, log: run.log)
            }
            made.append(object)
        }

        if !project.swiftFiles.isEmpty {
            let object = objects.appendingPathComponent("Swift.o")
            let sources = try preparedSources(project, in: run.work.appendingPathComponent("Sources/\(project.moduleName)"), &originals)
            let count = project.swiftFiles.count, place = project.kind == .app ? "" : " of \(project.name)"
            var arguments = swiftArguments(project, sources: sources, object: object, header:
                objects.appendingPathComponent("\(project.moduleName)-Swift.h")) + run.swiftImports
                + run.clangImports.flatMap { ["-Xcc", $0] }
            if project.kind == .library {
                arguments += ["-emit-module-path", run.work.appendingPathComponent("Modules/\(project.moduleName).swiftmodule").path]
            }
            try compile("Compiling \(count) Swift file\(count == 1 ? "" : "s")\(place)", to: object) {
                try compiler.compileSwift(arguments + ["-o", object.path])
            }
        }
        var nativeFiles = project.nativeFiles
        if project.keepsLog {
            let file = objects.appendingPathComponent("XphoneLog.c")
            try Data(LogKeeper.source.utf8).write(to: file)
            nativeFiles.append(file)
        }
        if project.kind != .library {
            let file = objects.appendingPathComponent("XphoneVersion.c")
            try Data(AppSupport.versionCheck.utf8).write(to: file)
            nativeFiles.append(file)
        }
        if project.kind != .library,
           let support = AppSupport.source(darkPictures: !project.darkImages.isEmpty, templates: project.templateImages, accent: project.kind == .app ? project.colors[project.accentColor] : nil) {
            let file = objects.appendingPathComponent("XphoneSupport.c")
            try Data(support.utf8).write(to: file)
            nativeFiles.append(file)
        }
        for (index, source) in nativeFiles.enumerated() {
            let object = objects.appendingPathComponent("\(index).o")
            try compile("Compiling \(source.lastPathComponent)", to: object) {
                try compiler.compileC(clangArguments(project, source: source, object: object, generated: objects, imports: run.clangImports))
            }
        }
        return made
    }

    /// The Swift files to compile. Files with `#Preview` blocks or macros are replaced by copies without them, and
    /// code that Xcode would write itself is added.
    private func preparedSources(_ project: Project, in folder: URL, _ originals: inout [String: String]) throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var texts: [String] = []
        let observable = Set(try project.swiftFiles.flatMap { MacroReplacer.observableClasses(in: try String(contentsOf: $0, encoding: .utf8)) })
        var sources = try project.swiftFiles.enumerated().map { index, file -> URL in
            let text = try String(contentsOf: file, encoding: .utf8)
            let cleaned = MacroReplacer.clean(PreviewRemover.clean(text), observable: observable)
            texts.append(cleaned)
            guard cleaned != text else { return file }
            let copy = folder.appendingPathComponent("\(index)/\(file.lastPathComponent)")
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(cleaned.utf8).write(to: copy)
            originals[copy.path] = file.path
            return copy
        }
        var extra = project.dataModels.compactMap { model in model.swiftSource().map { (model.name + "+Generated.swift", $0) } }
        if let symbols = AssetSymbols.source(images: project.imageNames, special: project.kind == .library ? [] : Array(Set(project.darkImages + project.templateImages)).sorted(), accent: project.accentColor, colors: project.colors, usedIn: texts,
                                             hasImageResource: (Double(project.deploymentTarget.split(separator: ".").first ?? "") ?? 0) >= 17) {
            extra.append(("XphoneAssets.swift", symbols))
        }
        if !observable.isEmpty { extra.append(("XphoneObservation.swift", MacroReplacer.observationSupport)) }
        if let bundle = project.resourceBundle {
            extra.append(("XphoneBundle.swift", """
            import Foundation
            extension Foundation.Bundle {
                nonisolated static let module = Bundle(url: Bundle.main.bundleURL.appendingPathComponent(\(AssetSymbols.quoted(bundle)))) ?? .main
            }

            """))
        }
        for (name, text) in extra {
            let file = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            sources.append(file)
        }
        return sources
    }

    // MARK: Making the app and its extensions

    private func make(_ project: Project, at bundle: URL, _ run: Run) throws {
        let fm = FileManager.default, executable = bundle.appendingPathComponent(project.moduleName)
        try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
        let objects = try compile(project, run)

        try run.step(project.kind == .app ? "Linking" : "Linking \(project.name)")
        let linked = try compiler.link(try linkArguments(
            project, objects: objects + run.libraryObjects, executable: executable,
            frameworks: project.frameworks + run.libraryFrameworks, needsCxx: run.needsCxx || usesCxx(project)))
        run.log += linked.log
        guard linked.exitCode == 0, fm.fileExists(atPath: executable.path) else {
            throw BuildError.linkFailed(linked.log, log: run.log)
        }
        try MachO.checkIOSExecutable(Data(contentsOf: executable, options: .mappedIfSafe))

        try copyResources(project, to: bundle)
        for library in project.libraries {
            try copyResources(library, to: library.resourceBundle.map(bundle.appendingPathComponent) ?? bundle)
        }
        try InfoPlist.data(for: project, sdkVersion: layout.sdkVersion).write(to: bundle.appendingPathComponent("Info.plist"))
        try Data((project.kind == .app ? "APPL????" : "XPC!????").utf8).write(to: bundle.appendingPathComponent("PkgInfo"))
    }

    private func copyResources(_ project: Project, to app: URL) throws {
        let fm = FileManager.default, scope = FileScope(app)
        func place(_ path: String) throws -> URL {
            // Some of these names come from files in the project, so they are never trusted.
            let target = try scope.resolve(path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            return target
        }
        for resource in project.resources {
            let target = try place(resource.path)
            // The app's own files win over a library's.
            if !fm.fileExists(atPath: target.path) { try copy(resource.source, to: target, inside: project.scope) }
        }
        for drawing in project.drawings {
            guard let draw else { continue }
            guard let data = try Self.asPDF(drawing.source, { draw($0, drawing.scale) }) else { throw BuildError.unreadablePicture(drawing.source.lastPathComponent) }
            try data.write(to: place(drawing.path))
        }
        for (path, data) in project.generated { try data.write(to: place(path)) }
        #if canImport(CoreData)
        for model in project.dataModels { try model.write(to: app, moduleName: project.moduleName) }
        #endif
        guard project.kind == .app, var icon = project.icon else { return }
        let flat = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? fm.removeItem(at: flat) }
        if ["icon", "svg", "pdf"].contains(icon.pathExtension) {
            guard let draw else { return }
            guard let data = try Self.asPDF(icon, { draw($0, 1) }) else { throw BuildError.unreadablePicture(icon.lastPathComponent) }
            try data.write(to: flat)
            icon = flat
        }
        for (name, size) in InfoPlist.iconFiles {
            try (resizeIcon?(icon, size) ?? Data(contentsOf: icon)).write(to: place(name))
        }
    }

    /// Copies a file or folder. Links are followed, but only to places inside the project.
    private func copy(_ source: URL, to target: URL, inside scope: FileScope?) throws {
        let fm = FileManager.default, source = source.resolvingSymlinksInPath()
        guard scope?.contains(source) != false else { return }
        guard try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return try fm.copyItem(at: source, to: target) }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: source.path) {
            let child = source.appendingPathComponent(name)
            // A folder reached through a link could contain itself.
            if (try? fm.destinationOfSymbolicLink(atPath: child.path)) != nil, FileScope(source).isFolder(child) { continue }
            try copy(child, to: target.appendingPathComponent(name), inside: scope)
        }
    }

    /// Hands a PDF of an SVG or an Icon Composer icon to `use`, and any other file as it is.
    public static func asPDF<T>(_ file: URL, _ use: (URL) -> T) throws -> T {
        let data: Data
        switch file.pathExtension.lowercased() {
        case "svg": data = try SVG(Data(contentsOf: file)).pdf()
        case "icon": data = try IconComposer(file).pdf()
        default: return use(file)
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: copy) }
        try data.write(to: copy)
        return use(copy)
    }

    private func usesCxx(_ project: Project) -> Bool {
        project.nativeFiles.contains { !["c", "m"].contains($0.pathExtension.lowercased()) }
    }

    // MARK: Arguments

    func swiftArguments(_ project: Project, sources: [URL], object: URL, header: URL) -> [String] {
        var arguments = ["-c"] + sources.map(\.path) + layout.swiftArguments(deploymentTarget: project.deploymentTarget)
        arguments += ["-module-name", project.moduleName] + project.swiftFlags
        for folder in project.headerFolders { arguments += ["-Xcc", "-I", "-Xcc", folder.path] }
        if let bridging = project.bridgingHeader { arguments += ["-import-objc-header", bridging.path] }
        // Lets Objective-C files use `#import "App-Swift.h"`.
        if !project.nativeFiles.isEmpty { arguments += ["-emit-objc-header-path", header.path] }
        if !project.hasMainFile { arguments.append("-parse-as-library") }
        if project.kind == .appExtension { arguments.append("-application-extension") }
        // Debug builds check assertions, but are optimised all the same.
        if project.isDebug { arguments += ["-assert-config", "Debug"] }
        return arguments
    }

    /// Arguments for clang's inner `-cc1` mode, because the outer `clang` command starts other programs.
    func clangArguments(_ project: Project, source: URL, object: URL, generated: URL, imports: [String] = []) -> [String] {
        let ext = source.pathExtension.lowercased()
        let language = ["c": "c", "m": "objective-c", "mm": "objective-c++"][ext] ?? "c++"
        let clangHeaders = layout.swiftResources.appendingPathComponent("clang")
        var arguments = [
            "-triple", "arm64-apple-ios\(project.deploymentTarget)", "-target-abi", "darwinpcs",
            "-target-cpu", "apple-a12", "-emit-obj", "-x", language, "-Os",
            "-mrelocation-model", "pic", "-pic-level", "2", "-mframe-pointer=non-leaf", "-funwind-tables=1",
            "-fblocks", "-fencode-extended-block-signature", "-fgnuc-version=4.2.1", "-stack-protector", "1",
            "-resource-dir", clangHeaders.path, "-fmodules-cache-path=\(layout.moduleCache.path)",
            "-I", generated.path,
        ] + project.clangFlags + imports
        for folder in project.headerFolders { arguments += ["-I", folder.path] }
        if ext.hasPrefix("m") {
            arguments += ["-fobjc-runtime=ios-\(project.deploymentTarget)", "-fobjc-arc", "-fobjc-exceptions",
                          "-fmodules", "-fimplicit-module-maps", "-fmax-type-align=16"] + SDKLayout.noFolderSearch + layout.moduleMapArguments
        }
        if language.hasSuffix("++") {
            arguments += ["-std=gnu++20", "-fcxx-exceptions", "-fexceptions"]
            if let sdk = layout.sdk { arguments += ["-internal-isystem", sdk.path + "/usr/include/c++/v1"] }
        } else {
            arguments += ["-std=gnu17"]
        }
        arguments += ["-internal-isystem", clangHeaders.appendingPathComponent("include").path]
        if let sdk = layout.sdk {
            arguments += ["-isysroot", sdk.path, "-target-sdk-version=\(layout.sdkVersion)",
                          "-internal-externc-isystem", sdk.path + "/usr/include",
                          "-internal-iframework", sdk.path + "/System/Library/Frameworks",
                          "-internal-iframework", sdk.path + "/System/Library/SubFrameworks"]
        }
        return arguments + ["-o", object.path, source.path]
    }

    func linkArguments(_ project: Project, objects: [URL], executable: URL, frameworks: [String], needsCxx: Bool) throws -> [String] {
        var arguments = [
            "-arch", "arm64",
            "-platform_version", "ios", project.deploymentTarget, layout.sdkVersion,
            "-dead_strip", "-ObjC",
            "-no_adhoc_codesign",
            "-rpath", "/usr/lib/swift", "-rpath", "@executable_path/Frameworks",
        ]
        if project.kind == .appExtension {
            // Extensions start in Apple's code, which then looks for the project's own `main`.
            arguments += ["-e", "_NSExtensionMain", "-application_extension"]
            if try project.hasEntryPoint() { arguments += ["-u", "_main"] }
        } else {
            arguments += ["-e", "_main"]
        }
        if let sdk = layout.sdk { arguments += ["-syslibroot", sdk.path] }
        for path in layout.librarySearchPaths { arguments += ["-L", path.path] }
        for path in layout.frameworkSearchPaths { arguments += ["-F", path.path] }
        arguments += objects.map(\.path)
        if needsCxx { arguments.append("-lc++") }
        for framework in frameworks { arguments += framework.hasPrefix("-l") ? [framework] : ["-framework", framework] }
        if project.kind == .appExtension { arguments += ["-framework", "Foundation"] }
        // Other libraries and frameworks come from link hints that the compiler puts in the object files.
        return arguments + ["-lSystem", "-lobjc", "-o", executable.path]
    }
}
