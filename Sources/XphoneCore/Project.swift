import Foundation

/// Everything a build needs to know about an app, read from an Xcode project or from a plain folder.
public struct Project: Equatable, Sendable {
    public static let defaultDeploymentTarget = "17.0"

    public struct Resource: Equatable, Sendable {
        public let source: URL
        /// The place inside the app.
        public let path: String
    }

    struct Drawing: Equatable, Sendable {
        let source: URL, path: String
        /// Nil keeps the picture's own size.
        let scale: Int?
    }

    public enum Kind: Sendable { case app, appExtension, library }

    public var kind = Kind.app
    public var name: String
    public var displayName: String
    public var bundleIdentifier: String
    public var version = "1.0"
    public var buildNumber = "1"
    public var deploymentTarget: String

    public var swiftFiles: [URL] = []
    /// C, Objective-C and C++ files.
    public var nativeFiles: [URL] = []
    public var headerFolders: [URL] = []
    public var bridgingHeader: URL?
    /// Apple's frameworks by name, and its other libraries as "-lz".
    public var frameworks: [String] = []
    public var swiftFlags: [String] = []
    public var clangFlags: [String] = []

    public var resources: [Resource] = []
    /// Text files that Xphone makes while reading, such as translations taken from a string catalog.
    public var generated: [String: Data] = [:]
    public var infoPlist: URL?
    /// Info.plist values that newer Xcode projects keep in their build settings.
    public var infoValues: [String: String] = [:]
    /// A whole Info.plist, for projects that describe it instead of having the file.
    var infoProperties: Data?
    public var icon: URL?
    /// Pictures and colours by name, for the code that Xphone writes to reach them.
    var imageNames: [String] = []
    var darkImages: [String] = []
    var templateImages: [String] = []
    var drawings: [Drawing] = []
    var accentColor = "AccentColor"
    var colors: [String: AssetCatalog.Color] = [:]
    var dataModels: [DataModel] = []
    /// Things in the project that the built app will be missing.
    public var warnings: [String] = []

    /// Swift packages and frameworks of the project, each after the ones it needs. They become part of the app itself.
    public var libraries: [Project] = []
    public var extensions: [Project] = []
    /// The folder that is open. Files that lead out of it are left out.
    var scope: FileScope?
    /// Makes the app save what it prints to a file, because Xphone can't see another app's messages.
    public var keepsLog = false
    /// Uses the project's Debug settings instead of the Release ones.
    public private(set) var isDebug = false
    /// The library's public header folder, and the folder its own files go in, if it has any.
    var publicHeaders: URL?
    var resourceBundle: String?

    /// The Swift module and executable name.
    public var moduleName: String { Self.identifier(from: name) }

    public var hasMainFile: Bool { swiftFiles.contains { $0.lastPathComponent == "main.swift" } }

    /// What to fix before building, or nil if the settings are fine.
    public var settingsProblem: String? {
        if !moduleName.contains(where: \.isLetter) { return "The name needs at least one letter from A to Z." }
        if Self.reservedNames.contains(moduleName) {
            return "\(moduleName) is the name of an Apple framework. Choose another name."
        }
        let parts = bundleIdentifier.split(separator: ".", omittingEmptySubsequences: false)
        let isValid = parts.count > 1 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        return isValid ? nil : "The bundle ID needs a form like com.example.app."
    }

    private static let reservedNames: Set<String> = [
        "Swift", "Foundation", "UIKit", "SwiftUI", "Combine", "Darwin", "Observation", "CoreData", "CoreGraphics",
    ]
    private static let nativeExtensions: Set<String> = ["c", "m", "mm", "cc", "cpp", "cxx"]
    /// Files that need Apple tools that don't run on iPhone, and have no replacement yet.
    private static let needsAppleTool = [
        "storyboard": "storyboards", "xib": "xib files", "xcmappingmodel": "Core Data mapping models", "metal": "Metal shaders",
        "intentdefinition": "intent definitions", "mlmodel": "Core ML models", "mlpackage": "Core ML models", "s": "assembly files",
    ]
    private static let notResources: Set<String> = [
        "h", "hpp", "md", "entitlements", "modulemap", "xcconfig", "resolved", "yml", "pch", "xctestplan", "docc",
    ]
    /// Folders that count as one file.
    static let bundles: Set<String> = ["xcassets", "xcdatamodeld", "bundle", "icon", "mlpackage"]
    private static let skippedFolders: Set<String> = [".build", "Pods", "Carthage", "DerivedData", "build"]
    private static let skippedSuffixes = [".xcodeproj", ".xcworkspace", ".playground", "Tests"]

    // MARK: Reading

    public static func read(_ folder: URL, name: String? = nil, debug: Bool = false) throws -> Project {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        var project: Project
        if let (file, xcode) = try xcodeProject(in: root, debug: debug) {
            let base = file.deletingLastPathComponent()
            project = try Project(xcode, root: base, inside: FileScope(root))
            var products = xcode.packageProducts, frameworks: Set<String> = []

            func add(frameworks ids: [String]) throws {
                for id in ids where frameworks.insert(id).inserted {
                    let target = try XcodeProject(file, in: root, target: id, debug: debug)
                    try add(frameworks: target.frameworkTargets)
                    var library = try Project(target, root: base, inside: FileScope(root))
                    library.kind = .library
                    library.headerFolders = try headerFolders(in: root)
                    products += target.packageProducts
                    project.libraries.append(library)
                }
            }
            try add(frameworks: xcode.frameworkTargets)
            for id in xcode.extensionTargets {
                let target = try XcodeProject(file, in: root, target: id, debug: debug)
                try add(frameworks: target.frameworkTargets)
                products += target.packageProducts
                var part = try Project(target, root: base, inside: FileScope(root))
                part.kind = .appExtension
                part.headerFolders = try headerFolders(in: root)
                project.extensions.append(part)
            }
            if !products.isEmpty {
                var modules = try PackageStore(project: root)
                    .modules(for: products, from: xcode.packages, deploymentTarget: project.deploymentTarget)
                if debug { for index in modules.indices { modules[index].defineDebug() } }
                project.libraries = modules + project.libraries
            }
        } else {
            let name = name ?? root.lastPathComponent
            project = Project(name: name, displayName: name, bundleIdentifier: defaultIdentifier(for: name),
                              deploymentTarget: defaultDeploymentTarget)
            project.scope = FileScope(root)
            try project.add(folder: root, excluding: [])
            if debug { project.defineDebug() }
        }
        project.isDebug = debug
        for index in project.libraries.indices { project.libraries[index].isDebug = debug }
        for index in project.extensions.indices { project.extensions[index].isDebug = debug }
        project.headerFolders = try headerFolders(in: root)
        guard !project.swiftFiles.isEmpty || !project.nativeFiles.isEmpty else { throw BuildError.noSourceFiles }
        guard try project.hasEntryPoint() else { throw BuildError.noEntryPoint }
        project.warnings += (project.libraries + project.extensions).flatMap { part in part.warnings.map { "\(part.name): \($0)" } }
        return project
    }

    private mutating func defineDebug() {
        swiftFlags += ["-D", "DEBUG"]
        clangFlags += ["-D", "DEBUG=1"]
    }

    /// One target of a Swift package.
    init(packageTarget target: PackageManifest.Target, manifest: PackageManifest, folder: URL, deploymentTarget: String) throws {
        self.init(name: target.name, displayName: target.name, bundleIdentifier: Self.defaultIdentifier(for: target.name),
                  deploymentTarget: deploymentTarget)
        kind = .library
        let fm = FileManager.default, scope = FileScope(folder)
        self.scope = scope
        let root = try scope.resolve(target.path ?? "Sources/" + target.name)
        guard fm.fileExists(atPath: root.path) else {
            throw PackageError.unreadable(manifest.name, "the folder of \(target.name) is missing")
        }
        let excluded = Set(try target.exclude.map { try scope.resolve($0, from: scope.relative(root)).path })
        // Packages must name their resources, so other files don't count.
        for source in target.sources.isEmpty ? [""] : target.sources {
            let url = try scope.resolve(source, from: scope.relative(root))
            if scope.isFolder(url) { try add(folder: url, excluding: excluded) } else { try add(file: url, relative: source) }
        }
        resources = []; generated = [:]; warnings = []; imageNames = []; darkImages = []; drawings = []; colors = [:]; infoPlist = nil; icon = nil
        for (path, isCopied) in target.resources {
            let url = try scope.resolve(path, from: scope.relative(root))
            if isCopied || !scope.isFolder(url) || url.pathExtension == "xcassets" {
                if ["xcassets", "xcstrings"].contains(url.pathExtension) { try add(file: url, relative: path) }
                else { add(url, as: url.lastPathComponent, from: path) }
            } else {
                var inner = self
                inner.swiftFiles = []; inner.nativeFiles = []
                try inner.add(folder: url, excluding: excluded)
                resources = inner.resources; generated = inner.generated; imageNames = inner.imageNames; drawings = inner.drawings; colors = inner.colors
            }
        }
        if !target.resources.isEmpty { resourceBundle = "\(manifest.name)_\(target.name).bundle".replacingOccurrences(of: "/", with: "_") }

        swiftFlags = target.swiftFlags + ["-swift-version", manifest.usesSwift6 ? "6" : "5", "-package-name", Self.identifier(from: manifest.name)]
        if target.swiftFlags.contains("-enable-experimental-feature") { swiftFlags.append("-enable-builtin-module") }
        clangFlags = target.clangFlags.map { flag in
            guard flag.hasPrefix("$TARGET/") else { return flag }
            // A header folder outside the package is replaced by the target's own.
            let folder = root.appendingPathComponent(String(flag.dropFirst(8)))
            return scope.contains(folder) ? folder.path : root.path
        }
        clangFlags += ["-D", "SWIFT_PACKAGE=1"]
        swiftFlags += ["-D", "SWIFT_PACKAGE"]
        frameworks = target.frameworks
        headerFolders = try Self.headerFolders(in: root)
        if !nativeFiles.isEmpty {
            let headers = try scope.resolve(target.publicHeaders ?? "include", from: scope.relative(root))
            if scope.isFolder(headers) { publicHeaders = headers }
        }
    }

    // MARK: Choosing the app

    /// An app that a folder can build.
    public struct App: Hashable, Sendable, Identifiable {
        /// The project file, from the folder.
        public let file: String
        public let name: String
        public var id: String { file + "\n" + name }
    }

    /// The `.xcodeproj`s in this folder and one level down, as in many downloaded projects.
    /// A `project.yml` counts where there is none, because XcodeGen makes the `.xcodeproj` from it.
    private static func projectFiles(in folder: URL) throws -> [URL] {
        let fm = FileManager.default
        func find(_ url: URL) throws -> [URL] {
            let found = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                .filter { $0.pathExtension == "xcodeproj" && fm.fileExists(atPath: $0.appendingPathComponent("project.pbxproj").path) }
                .sorted { $0.path < $1.path }
            return found.isEmpty ? XcodeGenSpec.fileNames.map(url.appendingPathComponent).filter(isSpec) : found
        }
        // Other tools use the same file name.
        func isSpec(_ file: URL) -> Bool {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
            return text.range(of: "(?m)^(targets|include):", options: .regularExpression) != nil
        }
        let inside = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            .filter { try isDirectory($0) && !skips($0.lastPathComponent) }.sorted { $0.path < $1.path }
        return try find(folder) + inside.flatMap(find)
    }

    /// Every iPhone app in the folder's projects. The first one is built if the person chose none.
    public static func apps(in folder: URL) throws -> [App] {
        let scope = FileScope(folder)
        return try projectFiles(in: scope.root).flatMap { file in
            ((try? XcodeProject.apps(in: file, inside: scope)) ?? []).map { App(file: scope.relative(file), name: $0) }
        }
    }

    private static func choiceFile(_ folder: URL) -> URL { folder.appendingPathComponent(".xphone/app") }

    /// The app that builds use now.
    public static func chosenApp(in folder: URL) throws -> App? {
        let apps = try apps(in: folder), saved = try? String(contentsOf: choiceFile(folder), encoding: .utf8)
        return apps.first { $0.id == saved } ?? apps.first
    }

    public static func choose(_ app: App, in folder: URL) throws {
        let file = choiceFile(folder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(app.id.utf8).write(to: file, options: .atomic)
    }

    /// The chosen app, read from its project file. Nil if the folder has no project file.
    static func xcodeProject(in folder: URL, debug: Bool = false) throws -> (file: URL, project: XcodeProject)? {
        let root = FileScope(folder).root
        if let app = try chosenApp(in: root) {
            let file = root.appendingPathComponent(app.file)
            return (file, try XcodeProject(file, in: root, app: app.name, debug: debug))
        }
        // Reading it says what is wrong with it.
        return try projectFiles(in: root).first.map { ($0, try XcodeProject($0, in: root)) }
    }

    /// Where the project's settings are written down.
    public enum SettingsPlace: Sendable { case xcodeProject, spec, none }
    public static func settingsPlace(of folder: URL) -> SettingsPlace {
        guard let files = try? projectFiles(in: FileScope(folder).root), let first = files.first else { return .none }
        let file = (try? chosenApp(in: folder))?.file ?? first.path
        return file.hasSuffix(".xcodeproj") ? .xcodeProject : .spec
    }

    private init(name: String, displayName: String, bundleIdentifier: String, deploymentTarget: String) {
        self.name = name
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.deploymentTarget = deploymentTarget
    }

    private init(_ xcode: XcodeProject, root: URL, inside scope: FileScope) throws {
        let name = xcode.setting("PRODUCT_NAME") ?? xcode.targetName
        self.init(name: name, displayName: name,
                  bundleIdentifier: xcode.setting("PRODUCT_BUNDLE_IDENTIFIER") ?? Self.defaultIdentifier(for: name),
                  deploymentTarget: Self.supported(xcode.setting("IPHONEOS_DEPLOYMENT_TARGET")))
        self.scope = scope
        version = xcode.setting("MARKETING_VERSION") ?? version
        buildNumber = xcode.setting("CURRENT_PROJECT_VERSION") ?? buildNumber
        warnings = xcode.warnings
        accentColor = xcode.setting("ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME") ?? accentColor
        let entitlements = xcode.entitlements
        if !entitlements.isEmpty {
            warnings.append("Capabilities must be added by your installer when it signs the app: \(entitlements.joined(separator: ", ")).")
        }
        frameworks = xcode.frameworks + Self.linked(xcode.setting("OTHER_LDFLAGS"))
        if let path = xcode.setting("INFOPLIST_FILE") {
            if let file = xcode.file(at: path) {
                if FileManager.default.fileExists(atPath: file.path) { infoPlist = file }
            } else { warnings.append(XcodeProject.outside(path)) }
        }
        if let path = xcode.setting("SWIFT_OBJC_BRIDGING_HEADER"), !path.isEmpty {
            bridgingHeader = xcode.file(at: path)
            if bridgingHeader == nil { warnings.append(XcodeProject.outside(path)) }
        }
        if xcode.setting("SWIFT_VERSION")?.hasPrefix("6") == true { swiftFlags += ["-swift-version", "6"] }
        let prefix = "INFOPLIST_KEY_"
        for key in xcode.settings.keys where key.hasPrefix(prefix) && !key.contains("_Generation") && !key.contains("[") {
            infoValues[String(key.dropFirst(prefix.count))] = xcode.setting(key)
        }
        displayName = infoValues["CFBundleDisplayName"] ?? name

        for condition in (xcode.setting("SWIFT_ACTIVE_COMPILATION_CONDITIONS") ?? "").split(separator: " ")
        where condition != "$(inherited)" { swiftFlags += ["-D", String(condition)] }
        if xcode.setting("SWIFT_DEFAULT_ACTOR_ISOLATION") == "MainActor" {
            swiftFlags += ["-default-isolation", "MainActor"]
        }
        if xcode.setting("SWIFT_APPROACHABLE_CONCURRENCY") == "YES" {
            for feature in ["DisableOutwardActorInference", "InferSendableFromCaptures", "GlobalActorIsolatedTypesUsability",
                            "InferIsolatedConformances", "NonisolatedNonsendingByDefault"] {
                swiftFlags += ["-enable-upcoming-feature", feature]
            }
        }
        for key in xcode.settings.keys.sorted() where xcode.setting(key) == "YES" {
            guard let feature = Self.swiftFeature(key), !swiftFlags.contains(feature) else { continue }
            swiftFlags += ["-enable-upcoming-feature", feature]
        }
        for definition in (xcode.settings["GCC_PREPROCESSOR_DEFINITIONS"] ?? "").split(separator: " ")
        where !definition.contains("$(") { clangFlags += ["-D", String(definition)] }

        for source in xcode.sources { try add(file: source, relative: source.lastPathComponent) }
        for resource in xcode.resources { try add(file: resource, relative: Self.relative(resource, to: root)) }
        for folder in xcode.syncedFolders { try add(folder: folder, excluding: xcode.excluded) }

        if let properties = xcode.infoProperties {
            infoProperties = try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0)
            infoPlist = nil
        }
        // Values that the app's own Info.plist fixes win over the settings.
        let own = try InfoPlist.own(self)
        func text(_ key: String) -> String? { own[key].map { "\($0)" }.flatMap { $0.isEmpty ? nil : $0 } }
        version = text("CFBundleShortVersionString") ?? version
        buildNumber = text("CFBundleVersion") ?? buildNumber
        displayName = infoValues["CFBundleDisplayName"] ?? text("CFBundleDisplayName") ?? displayName
        if xcode.setting("PRODUCT_BUNDLE_IDENTIFIER") == nil { bundleIdentifier = text("CFBundleIdentifier") ?? bundleIdentifier }
    }

    /// The Swift feature that a build setting such as SWIFT_UPCOMING_FEATURE_EXISTENTIAL_ANY turns on.
    static func swiftFeature(_ setting: String) -> String? {
        if setting == "SWIFT_ENABLE_BARE_SLASH_REGEX" { return "BareSlashRegexLiterals" }
        let prefix = "SWIFT_UPCOMING_FEATURE_"
        guard setting.hasPrefix(prefix) else { return nil }
        let name = String(setting.dropFirst(prefix.count))
        let special = ["DISABLE_OUTWARD_ACTOR_ISOLATION": "DisableOutwardActorInference", "IMPLICIT_OPEN_EXISTENTIALS": "ImplicitOpenExistentials",
                       "IMPORT_OBJC_FORWARD_DECLS": "ImportObjcForwardDeclarations"]
        return special[name] ?? name.split(separator: "_").map { $0.capitalized }.joined()
    }

    /// Apple's libraries and frameworks that linker flags name. The rest isn't needed: `-ObjC` is always on.
    static func linked(_ flags: String?) -> [String] {
        let words = (flags ?? "").split(separator: " ").map { $0.trimmingCharacters(in: ["\""]) }
        return zip(words, words.dropFirst() + [""]).compactMap { word, next in
            if ["-framework", "-weak_framework"].contains(word), !next.isEmpty { return next }
            return word.hasPrefix("-l") && word.count > 2 ? word : nil
        }
    }

    /// The project's own minimum iOS, moved into the range that Xphone can build for.
    private static func supported(_ version: String?) -> String {
        guard let version, let number = Double(version.split(separator: ".").prefix(2).joined(separator: ".")) else {
            return defaultDeploymentTarget
        }
        if number < 16 { return "16.0" }
        return number > (Double(SDKStore.neededVersion) ?? number) ? SDKStore.neededVersion : version
    }

    private mutating func add(folder: URL, excluding excluded: Set<String>, relative: String = "") throws {
        for entry in try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ).sorted(by: { $0.path < $1.path }) where !excluded.contains(entry.standardizedFileURL.path) {
            let path = relative.isEmpty ? entry.lastPathComponent : relative + "/" + entry.lastPathComponent
            let isPlainFolder = try Self.isDirectory(entry) && !Self.bundles.contains(entry.pathExtension)
            if !isPlainFolder {
                try add(file: entry, relative: path)
            } else if !Self.skips(entry.lastPathComponent) {
                try add(folder: entry, excluding: excluded, relative: path)
            }
        }
    }

    /// Sorts one file into the part of the build that uses it.
    private mutating func add(file: URL, relative path: String) throws {
        let name = file.lastPathComponent, ext = file.pathExtension.lowercased()
        guard FileManager.default.fileExists(atPath: file.path) else {
            warnings.append("\(path) is in the project but the file is missing.")
            return
        }
        // A link in the project can lead anywhere on the phone that Xphone may read.
        if let scope, !scope.contains(file) {
            warnings.append(XcodeProject.outside(path))
            return
        }
        if let kind = Self.needsAppleTool[ext] {
            warnings.append("\(path) was left out: \(kind) can't be compiled on iPhone yet.")
        } else if ext == "icon" {
            guard icon?.pathExtension != "icon" else { return }
            do {
                _ = try IconComposer(file).pdf()
                icon = file
            } catch { warnings.append("\(path) was left out: \(error.localizedDescription).") }
        } else if ext == "xcassets" {
            let catalog = try AssetCatalog(file)
            icon = icon ?? catalog.icon
            catalog.images.forEach { if !isStandIn($0.source, path + "/" + $0.source.lastPathComponent) { add($0.source, as: $0.path, from: path) } }
            drawings += catalog.drawings
            darkImages += catalog.darkNames
            templateImages += catalog.templateNames
            warnings += catalog.problems.map { "\(path)/\($0)" }
            imageNames += catalog.imageNames
            colors.merge(catalog.colors) { first, _ in first }
            warnings += catalog.skipped.map { "\(path)/\($0) was left out: it has no picture that Xphone can use, such as PNG, JPEG, PDF or SVG." }
        } else if ext == "xcdatamodeld" {
            dataModels.append(try DataModel(file))
        } else if ext == "xcstrings" {
            let table = file.deletingPathExtension().lastPathComponent
            for (path, text) in try StringCatalog.files(Data(contentsOf: file), table: table) { generated[path] = text }
        } else if ext == "swift" {
            if name != "Package.swift", !swiftFiles.contains(file) { swiftFiles.append(file) }
        } else if Self.nativeExtensions.contains(ext) {
            if !nativeFiles.contains(file) { nativeFiles.append(file) }
        } else if name == "Info.plist" || file.path == infoPlist?.path {
            infoPlist = infoPlist ?? file
        } else if !Self.notResources.contains(ext) {
            if isStandIn(file, path) { return }
            // iOS looks for resources at the top of the app, except .lproj folders.
            let parent = file.deletingLastPathComponent().lastPathComponent
            add(file, as: parent.hasSuffix(".lproj") ? parent + "/" + name : name, from: path)
        }
    }

    /// Git LFS keeps large files elsewhere and leaves a few lines of text in their place.
    private mutating func isStandIn(_ file: URL, _ path: String) -> Bool {
        guard GitHubSync.isPointer(file) else { return false }
        warnings.append("\(path) was left out: GitHub keeps the real file in Git LFS, which Xphone can't download.")
        return true
    }

    private mutating func add(_ source: URL, as destination: String, from path: String) {
        if resources.contains(where: { $0.path == destination }) {
            warnings.append("\(path) was left out: another file is already called \(destination).")
        } else {
            resources.append(Resource(source: source, path: destination))
        }
    }

    func hasEntryPoint() throws -> Bool {
        if (swiftFiles + nativeFiles).contains(where: { $0.deletingPathExtension().lastPathComponent == "main" }) {
            return true
        }
        return try swiftFiles.contains { url in
            try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).contains { line in
                let text = line.trimmingCharacters(in: .whitespaces)
                return ["@main", "@UIApplicationMain"].contains { text == $0 || text.hasPrefix($0 + " ") }
            }
        }
    }

    private static func headerFolders(in root: URL) throws -> [URL] {
        var folders: [URL] = []
        func scan(_ folder: URL) throws {
            let entries = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            if entries.contains(where: { ["h", "hpp"].contains($0.pathExtension) }) { folders.append(folder) }
            for entry in entries.sorted(by: { $0.path < $1.path })
            where try isDirectory(entry) && !skips(entry.lastPathComponent) { try scan(entry) }
        }
        try scan(root)
        return folders
    }

    private static func skips(_ folder: String) -> Bool {
        skippedFolders.contains(folder) || skippedSuffixes.contains(where: folder.hasSuffix)
    }

    private static func isDirectory(_ url: URL) throws -> Bool {
        try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    }

    private static func relative(_ url: URL, to root: URL) -> String {
        let base = root.standardizedFileURL.path + "/"
        return url.path.hasPrefix(base) ? String(url.path.dropFirst(base.count)) : url.lastPathComponent
    }

    public static func defaultIdentifier(for name: String) -> String {
        "com.xphone." + identifier(from: name).replacingOccurrences(of: "_", with: "-")
    }

    static func identifier(from name: String) -> String {
        let result = String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        return result.first?.isNumber == true ? "_" + result : result
    }
}
