import Foundation

/// Reads XcodeGen's `project.yml`, which describes an Xcode project in a short form. It becomes the same objects that
/// an Xcode project file holds, so everything after this is shared.
/// Written from XcodeGen's documentation: https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md
struct XcodeGenSpec {
    typealias Object = XcodeProject.Object
    static let fileNames = ["project.yml", "project.yaml"]

    private(set) var objects: [String: Object] = [:]
    let projectID = "project"

    private let root: URL, scope: FileScope, spec: Yaml
    private var counter = 0
    private var configuration: String
    private let isDebug: Bool

    init(_ file: URL, inside scope: FileScope, debug: Bool = false) throws {
        self.scope = scope
        isDebug = debug
        configuration = debug ? "Debug" : "Release"
        root = file.deletingLastPathComponent().standardizedFileURL
        var notes: [String] = []
        do { spec = try Self.load(file, inside: scope, &notes, depth: 0) } catch {
            throw XcodeProject.ReadError.badSpec(file.lastPathComponent, error.localizedDescription)
        }
        let kinds = spec["configs"]?.map ?? [:]
        if !kinds.isEmpty, kinds[configuration] == nil, let name = kinds.filter({ $0.value.text == (debug ? "debug" : "release") }).keys.min() { configuration = name }

        var targets: [String: Yaml] = [:]
        for (name, target) in spec["targets"]?.map ?? [:] {
            var full = Yaml.map([:])
            for template in target["templates"]?.texts ?? [] {
                let values = (target["templateAttributes"]?.map ?? [:]).compactMapValues(\.text)
                full = full.merging((spec["targetTemplates"]?[template] ?? .map([:])).replacing(values))
            }
            full = full.merging(target).replacing(["target_name": name])
            // A target for several systems stands for one target each.
            if case .list(let platforms)? = full["platform"] {
                guard platforms.contains(where: { $0.text == "iOS" }) else { continue }
                let ends = full["platformSuffix"] == nil && full["platformPrefix"] == nil ? ("", "_iOS")
                    : (full["platformPrefix"]?.text ?? "", full["platformSuffix"]?.text ?? "")
                full = Yaml.map(["settings": .map(["base": .map(["PRODUCT_NAME": .text(name, isQuoted: true)])])]).merging(full.with("settings", Self.full(full["settings"])))
                targets[ends.0 + name + ends.1] = full.with("platform", .text("iOS", isQuoted: true)).replacing(["platform": "iOS"])
            } else {
                targets[name] = full
            }
        }

        var project: Object = ["isa": "PBXProject", "name": spec["name"]?.text ?? root.lastPathComponent]
        project["targets"] = targets.keys.sorted().map { "target " + $0 }
        project["packageReferences"] = packages()
        project["warnings"] = notes
        // What XcodeGen itself sets for debug builds.
        var base = debug ? ["SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG", "GCC_PREPROCESSOR_DEFINITIONS": "$(inherited) DEBUG=1"] : [:]
        if let version = spec["options"]?["deploymentTarget"]?["iOS"]?.text { base["IPHONEOS_DEPLOYMENT_TARGET"] = version }
        project["buildConfigurationList"] = configurations(base.merging(settings(spec["settings"])) { $1 }, spec["configFiles"])
        objects[projectID] = project
        for (name, target) in targets { add(target, name) }
    }

    /// The file and the ones it includes. What the file itself says wins.
    private static func load(_ file: URL, inside scope: FileScope, _ notes: inout [String], depth: Int) throws -> Yaml {
        let own = try Yaml.parse(String(contentsOf: file, encoding: .utf8))
        guard depth < 8, let include = own["include"] else { return own }
        var result = Yaml.map([:])
        for part in include.items.isEmpty ? [include] : include.items {
            guard let path = part.text ?? part["path"]?.text else { continue }
            if path.contains("/") { notes.append("\(path) is in another folder, so the paths in it may be read wrongly.") }
            let other = file.deletingLastPathComponent().appendingPathComponent(path)
            guard scope.contains(other) else { notes.append(XcodeProject.outside(path)); continue }
            result = result.merging(try load(other, inside: scope, &notes, depth: depth + 1))
        }
        return result.merging(own)
    }

    private mutating func add(_ object: Object) -> String {
        counter += 1
        objects["object \(counter)"] = object
        return "object \(counter)"
    }

    // MARK: Settings

    /// Settings have a short form that lists them directly.
    private static func full(_ settings: Yaml?) -> Yaml {
        guard let settings else { return .map(["base": .map([:])]) }
        return ["base", "configs", "groups"].contains { settings[$0] != nil } ? settings : .map(["base": settings])
    }

    private func settings(_ value: Yaml?, depth: Int = 0) -> [String: String] {
        guard depth < 8 else { return [:] }
        let all = Self.full(value)
        var result: [String: String] = [:]
        for group in all["groups"]?.texts ?? [] { result.merge(settings(spec["settingGroups"]?[group], depth: depth + 1)) { $1 } }
        for (key, value) in all["base"]?.map ?? [:] {
            result[key] = value.flag.map { $0 ? "YES" : "NO" } ?? value.text ?? value.texts.joined(separator: " ")
        }
        for (name, extra) in (all["configs"]?.map ?? [:]).sorted(by: { $0.key < $1.key })
        where configuration.lowercased().contains(name.lowercased()) {
            result.merge(settings(extra, depth: depth + 1)) { $1 }
        }
        return result
    }

    private mutating func configurations(_ settings: [String: String], _ files: Yaml?) -> String {
        var object: Object = ["isa": "XCBuildConfiguration", "name": isDebug ? "Debug" : "Release", "buildSettings": settings]
        if let path = files?.text ?? files?[configuration]?.text { object["baseConfigurationReference"] = reference(path) }
        let id = add(object)
        return add(["isa": "XCConfigurationList", "buildConfigurations": [id]])
    }

    private mutating func reference(_ path: String, from tree: String = "SOURCE_ROOT") -> String {
        add(["isa": "PBXFileReference", "path": path, "sourceTree": tree])
    }

    // MARK: Packages

    private mutating func packages() -> [String] {
        var ids: [String] = (spec["localPackages"]?.texts ?? []).map { add(["relativePath": $0]) }
        for (_, package) in (spec["packages"]?.map ?? [:]).sorted(by: { $0.key < $1.key }) {
            if let path = package["path"]?.text { ids.append(add(["relativePath": path])); continue }
            guard let link = package["url"]?.text ?? package["github"]?.text.map({ "https://github.com/" + $0 }) else { continue }
            func text(_ names: String...) -> String? { names.compactMap { package[$0]?.text }.first }
            let rule: [String: String]
            if let version = text("exactVersion", "version") { rule = ["kind": "exactVersion", "version": version] }
            else if let version = text("minorVersion") { rule = ["kind": "upToNextMinorVersion", "minimumVersion": version] }
            else if let branch = text("branch") { rule = ["kind": "branch", "branch": branch] }
            else if let revision = text("revision") { rule = ["kind": "revision", "revision": revision] }
            else if let low = text("minVersion"), let high = text("maxVersion") {
                rule = ["kind": "versionRange", "minimumVersion": low, "maximumVersion": high]
            } else { rule = ["kind": "upToNextMajorVersion", "minimumVersion": text("from", "majorVersion") ?? ""] }
            ids.append(add(["repositoryURL": link, "requirement": rule]))
        }
        return ids
    }

    // MARK: Targets

    private mutating func add(_ target: Yaml, _ name: String) {
        var object: Object = ["isa": "PBXNativeTarget", "name": name,
                              "productType": "com.apple.product-type." + (target["type"]?.text ?? "application").replacingOccurrences(of: "framework.static", with: "framework")]
        let platform = target["platform"]?.text ?? "auto", destinations = target["supportedDestinations"]?.texts ?? []
        let isForIPhone = platform == "iOS" || platform == "auto" && (destinations.isEmpty || destinations.contains("iOS"))
        var own = ["SDKROOT": isForIPhone ? "iphoneos" : ["macOS": "macosx", "tvOS": "appletvos", "watchOS": "watchos"][platform] ?? "other"]
        if let version = target["deploymentTarget"]?.text ?? target["deploymentTarget"]?["iOS"]?.text { own["IPHONEOS_DEPLOYMENT_TARGET"] = version }
        own.merge(settings(target["settings"])) { $1 }
        if own["PRODUCT_BUNDLE_IDENTIFIER"] == nil, settings(spec["settings"])["PRODUCT_BUNDLE_IDENTIFIER"] == nil,
           let prefix = spec["options"]?["bundleIdPrefix"]?.text {
            own["PRODUCT_BUNDLE_IDENTIFIER"] = prefix + "." + name.replacingOccurrences(of: "_", with: "-")
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
        }
        if let info = target["info"] {
            // XcodeGen writes this Info.plist itself, so the file is usually not on GitHub.
            object["infoProperties"] = info["properties"]?.plist as? [String: Any] ?? [String: Any]()
            own["INFOPLIST_FILE"] = own["INFOPLIST_FILE"] ?? info["path"]?.text
        }
        if let entitlements = target["entitlements"] {
            object["entitlements"] = entitlements["properties"]?.map.keys.sorted() ?? []
            own["CODE_SIGN_ENTITLEMENTS"] = own["CODE_SIGN_ENTITLEMENTS"] ?? entitlements["path"]?.text
        }
        object["buildConfigurationList"] = configurations(own, target["configFiles"])

        var folders: [String] = [], files: [String] = [], frameworks: [String] = [], products: [String] = [], dependencies: [String] = []
        var warnings: [String] = []
        let sources = target["sources"] ?? .list([])
        for source in sources.items.isEmpty ? [sources] : sources.items {
            guard let path = source.text ?? source["path"]?.text, !path.isEmpty, source["buildPhase"]?.text != "none" else { continue }
            if source["buildPhase"]?["copyFiles"] != nil { warnings.append("The copy step for \(path) was skipped."); continue }
            let url = root.appendingPathComponent(path).standardizedFileURL
            guard scope.contains(url) else { warnings.append(XcodeProject.outside(path)); continue }
            guard FileManager.default.fileExists(atPath: url.path) else {
                if source["optional"]?.flag != true { warnings.append("\(path) is in project.yml but it is missing.") }
                continue
            }
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isFolder, !Project.bundles.contains(url.pathExtension), source["type"]?.text != "folder" {
                let left = excluded(in: url, excludes: source["excludes"]?.texts ?? [], includes: source["includes"]?.texts ?? [])
                let exception = add(["membershipExceptions": left])
                folders.append(add(["isa": "PBXFileSystemSynchronizedRootGroup", "path": path, "sourceTree": "SOURCE_ROOT", "exceptions": [exception]]))
            } else {
                files.append(add(["fileRef": reference(path)]))
            }
        }
        for dependency in target["dependencies"]?.items ?? [] {
            if let other = dependency["target"]?.text {
                if other.contains("/") { warnings.append("\(other) was left out: it is in another project.") }
                dependencies.append(add(["target": "target " + other]))
            } else if let package = dependency["package"]?.text {
                let names = (dependency["products"]?.texts ?? []) + (dependency["product"]?.texts ?? [])
                products += (names.isEmpty ? [package] : names).map { add(["productName": $0]) }
            } else if let name = dependency["sdk"]?.text {
                frameworks.append(add(["fileRef": reference(name, from: "SDKROOT")]))
            } else if let name = dependency["framework"]?.text ?? dependency["carthage"]?.text {
                frameworks.append(add(["fileRef": reference(name)]))
            }
        }
        var phases = [add(["isa": "PBXResourcesBuildPhase", "files": files]), add(["isa": "PBXFrameworksBuildPhase", "files": frameworks])]
        for key in ["preBuildScripts", "prebuildScripts", "postCompileScripts", "postBuildScripts", "postbuildScripts", "buildToolPlugins"] {
            for script in target[key]?.items ?? [] {
                phases.append(add(["isa": "PBXShellScriptBuildPhase", "name": script["name"]?.text ?? script["plugin"]?.text ?? "Run Script"]))
            }
        }
        object["buildPhases"] = phases
        object["fileSystemSynchronizedGroups"] = folders
        object["packageProductDependencies"] = products
        object["dependencies"] = dependencies
        object["warnings"] = warnings
        objects["target " + name] = object
    }

    /// The files and folders in a folder that its patterns leave out.
    private func excluded(in folder: URL, excludes: [String], includes: [String]) -> [String] {
        guard !excludes.isEmpty || !includes.isEmpty else { return [] }
        func matches(_ path: String, _ patterns: [String]) -> Bool {
            patterns.contains { Glob.matches($0.hasSuffix("/") ? String($0.dropLast()) : $0, path) }
        }
        let scope = FileScope(folder)
        var result: [String] = []
        func scan(_ url: URL, isIncluded: Bool) {
            for child in (try? scope.children(of: url)) ?? [] {
                let path = scope.relative(child), isIncluded = isIncluded || matches(path, includes)
                if matches(path, excludes) { result.append(path) }
                else if scope.isFolder(child), !Project.bundles.contains(child.pathExtension) { scan(child, isIncluded: isIncluded) }
                else if !isIncluded { result.append(path) }
            }
        }
        scan(scope.root, isIncluded: includes.isEmpty)
        return result
    }
}

private extension Yaml {
    func with(_ key: String, _ value: Yaml) -> Yaml { .map(map.merging([key: value]) { $1 }) }
}
