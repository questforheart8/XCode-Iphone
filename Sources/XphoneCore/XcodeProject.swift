import Foundation

/// Reads the app target of an `.xcodeproj` or of XcodeGen's `project.yml`: which files it builds, and the settings that matter for an IPA.
struct XcodeProject {
    enum ReadError: Error, LocalizedError {
        case unreadable(String)
        case noAppTarget
        case badSpec(String, String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let why): return "The Xcode project file can't be read: \(why)."
            case .noAppTarget: return "The Xcode project has no iPhone app target."
            case .badSpec(let file, let why): return "\(file) can't be read. \(why)."
            }
        }
    }

    let targetName: String
    /// Files and folders in the target's build phases. Folders stand for everything inside them.
    private(set) var sources: [URL] = []
    private(set) var resources: [URL] = []
    /// Folders that Xcode 16 and later keep in step with the disk, and the files left out of them.
    private(set) var syncedFolders: [URL] = []
    private(set) var excluded: Set<String> = []
    private(set) var frameworks: [String] = []
    private(set) var warnings: [String] = []
    let settings: [String: String]
    /// Other targets that this one needs, by their id in the project file.
    private(set) var extensionTargets: [String] = []
    private(set) var frameworkTargets: [String] = []
    /// Names of the package products this target uses.
    private(set) var packageProducts: [String] = []
    /// Every package the project mentions.
    private(set) var packages: [PackageReference] = []

    typealias Object = [String: Any]
    /// Everything in the project file, by id.
    let objects: [String: Object]
    let projectID: String, targetID: String
    /// The whole Info.plist, for projects that describe it instead of having the file.
    let infoProperties: Object?
    private var parents: [String: String] = [:]
    private let root: URL
    /// The folder that is open. Nothing outside it is read or written, whatever the project file says.
    private let scope: FileScope

    /// Everything in a project file by id, and the id of the project itself.
    private static func load(_ file: URL, inside scope: FileScope, debug: Bool = false) throws -> ([String: Object], String) {
        if file.pathExtension != "xcodeproj" {
            let spec = try XcodeGenSpec(file, inside: scope, debug: debug)
            return (spec.objects, spec.projectID)
        }
        let data = try Data(contentsOf: file.appendingPathComponent("project.pbxproj"))
        guard let top = (try? OldPlist.parse(data))?.value as? Object,
              let raw = top["objects"] as? Object, let rootID = top["rootObject"] as? String else {
            throw ReadError.unreadable("its format is unknown")
        }
        return (raw.compactMapValues { $0 as? Object }, rootID)
    }

    /// The names of the app targets that can run on an iPhone. Those that say so come before those that say nothing.
    static func apps(in file: URL, inside scope: FileScope) throws -> [String] {
        let (objects, project) = try load(file, inside: scope)
        return appTargets(objects, project).map { objects[$0]?["name"] as? String ?? "App" }
    }

    private static func appTargets(_ objects: [String: Object], _ project: String) -> [String] {
        let targets = (objects[project]?["targets"] as? [String] ?? []).filter { objects[$0].map(product) == "application" }
        func isForIPhone(_ id: String) -> Bool? {
            let all = settings(objects[project]!, objects).merging(settings(objects[id]!, objects)) { $1 }
            if let platforms = all["SUPPORTED_PLATFORMS"], !platforms.contains("$(") { return platforms.contains("iphoneos") }
            return all["SDKROOT"].flatMap { $0 == "auto" || $0.contains("$(") ? nil : $0 == "iphoneos" }
        }
        return targets.filter { isForIPhone($0) == true } + targets.filter { isForIPhone($0) == nil }
    }

    /// `file` is the `.xcodeproj` folder or the `project.yml`. `target` is an id in it. Without one, the app called
    /// `app` is read, or else the first iPhone app. `folder` is the open folder, which may be one level up.
    init(_ file: URL, in folder: URL, target wanted: String? = nil, app: String? = nil, debug: Bool = false) throws {
        root = file.deletingLastPathComponent().standardizedFileURL
        scope = FileScope(folder)
        let (objects, rootID) = try Self.load(file, inside: scope, debug: debug)
        self.objects = objects

        let project = objects[rootID] ?? [:]
        projectID = rootID
        let apps = Self.appTargets(objects, rootID)
        guard let id = wanted ?? apps.first(where: { objects[$0]?["name"] as? String == app }) ?? apps.first,
              let target = objects[id] else { throw ReadError.noAppTarget }
        targetID = id
        targetName = target["name"] as? String ?? "App"
        infoProperties = target["infoProperties"] as? Object
        warnings = (wanted == nil ? project["warnings"] as? [String] ?? [] : []) + (target["warnings"] as? [String] ?? [])
        for (id, object) in objects {
            for child in object["children"] as? [String] ?? [] { parents[child] = id }
        }
        // Later ones win: the project's settings file, the project, the target's settings file, the target.
        var all: [String: String] = [:]
        for owner in [project, target] {
            let configuration = Self.configuration(owner, objects, debug: debug)
            if let id = configuration["baseConfigurationReference"] as? String,
               let file = Self.url(of: id, objects, parents, root) {
                all.merge(Self.settingsFile(file, inside: scope, &warnings), uniquingKeysWith: Self.inherit)
            }
            all.merge(Self.settings(owner, objects, debug: debug), uniquingKeysWith: Self.inherit)
        }
        // What is left has nothing to inherit from.
        settings = all.mapValues { Self.inherit("", $0) }
        for id in target["dependencies"] as? [String] ?? [] {
            guard let other = objects[id]?["target"] as? String, let object = objects[other] else { continue }
            switch Self.product(object) {
            case "app-extension": extensionTargets.append(other)
            case "framework", "library.static": frameworkTargets.append(other)
            case let kind: warnings.append("\(object["name"] as? String ?? "A target") was left out: Xphone can't build \(kind) targets.")
            }
        }

        for id in target["buildPhases"] as? [String] ?? [] { read(phase: objects[id] ?? [:]) }
        for id in target["fileSystemSynchronizedGroups"] as? [String] ?? [] {
            guard let folder = url(of: id), isInside(folder) else { continue }
            syncedFolders.append(folder)
            for exception in objects[id]?["exceptions"] as? [String] ?? [] {
                for path in objects[exception]?["membershipExceptions"] as? [String] ?? [] {
                    excluded.insert(folder.appendingPathComponent(path).standardizedFileURL.path)
                }
            }
        }
        packageProducts = (target["packageProductDependencies"] as? [String] ?? [])
            .compactMap { objects[$0]?["productName"] as? String }
        for id in project["packageReferences"] as? [String] ?? [] {
            guard let object = objects[id] else { continue }
            if let path = object["relativePath"] as? String {
                packages.append(PackageReference(location: .folder(root.appendingPathComponent(path).standardizedFileURL)))
            } else if let link = object["repositoryURL"] as? String {
                let rule = object["requirement"] as? Object ?? [:]
                func text(_ key: String) -> String { rule[key] as? String ?? "" }
                let requirement: PackageReference.Requirement
                switch rule["kind"] as? String {
                case "exactVersion": requirement = .exact(text("version"))
                case "branch": requirement = .branch(text("branch"))
                case "revision": requirement = .revision(text("revision"))
                case "upToNextMinorVersion": requirement = .upToNextMinor(text("minimumVersion"))
                case "versionRange": requirement = .range(text("minimumVersion"), text("maximumVersion"))
                default: requirement = .upToNextMajor(text("minimumVersion"))
                }
                packages.append(PackageReference(location: .link(link, requirement)))
            }
        }
    }

    /// The capabilities the target asks for, such as `application-groups`.
    var entitlements: [String] {
        var keys = objects[targetID]?["entitlements"] as? [String] ?? []
        if let path = setting("CODE_SIGN_ENTITLEMENTS"), let file = file(at: path), let data = try? Data(contentsOf: file) {
            keys += ((try? PropertyListSerialization.propertyList(from: data, format: nil)) as? Object ?? [:]).keys
        }
        // Every signed app has these two.
        let names = Set(keys).subtracting(["application-identifier", "get-task-allow"])
        return names.map { $0.replacingOccurrences(of: "com.apple.developer.", with: "").replacingOccurrences(of: "com.apple.security.", with: "") }.sorted()
    }

    /// The last part of a product type, such as `application`.
    private static func product(_ target: Object) -> String {
        (target["productType"] as? String ?? "script").replacingOccurrences(of: "com.apple.product-type.", with: "")
    }

    private mutating func read(phase: Object) {
        let files = (phase["files"] as? [String] ?? []).compactMap { objects[$0]?["fileRef"] as? String }
        switch phase["isa"] as? String {
        case "PBXSourcesBuildPhase": sources += files.flatMap(expand).filter { isInside($0) }
        case "PBXResourcesBuildPhase": resources += files.flatMap(expand).filter { isInside($0) }
        case "PBXFrameworksBuildPhase":
            for id in files {
                let name = ((objects[id]?["path"] as? String ?? "") as NSString).lastPathComponent
                if name.hasSuffix(".framework"), objects[id]?["sourceTree"] as? String == "SDKROOT" {
                    frameworks.append(String(name.dropLast(10)))
                } else if name.hasPrefix("lib"), name.hasSuffix(".tbd") {
                    frameworks.append("-l" + name.dropFirst(3).dropLast(4))
                } else if objects[id]?["sourceTree"] as? String == "BUILT_PRODUCTS_DIR" {
                    continue  // Made by another target of the project.
                } else if !name.isEmpty {
                    warnings.append("\(name) was left out: only Apple's frameworks can be linked yet.")
                }
            }
        case "PBXShellScriptBuildPhase":
            warnings.append("The build script \"\(phase["name"] as? String ?? "Run Script")\" was skipped: iOS can't run scripts.")
        case "PBXCopyFilesBuildPhase":
            // Extensions and frameworks are put in place by Xphone itself.
            let kinds = Set(files.map { ((objects[$0]?["path"] as? String ?? "") as NSString).pathExtension })
            if !kinds.isSubset(of: ["appex", "framework"]) { warnings.append("The \"\(phase["name"] as? String ?? "Copy Files")\" step was skipped.") }
        default: break
        }
    }

    /// Translated files are listed as a group with one child per language.
    private func expand(_ id: String) -> [URL] {
        if let children = objects[id]?["children"] as? [String], objects[id]?["isa"] as? String == "PBXVariantGroup" {
            return children.compactMap(url)
        }
        return url(of: id).map { [$0] } ?? []
    }

    private mutating func isInside(_ url: URL) -> Bool {
        if scope.contains(url) { return true }
        warnings.append(Self.outside(url.lastPathComponent))
        return false
    }

    static func outside(_ name: String) -> String { "\(name) was left out: it is outside the project's folder." }

    /// A file that a setting names, or nil if it is outside the folder that is open.
    func file(at path: String) -> URL? {
        let file = path.hasPrefix(root.path + "/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        return scope.contains(file) ? file.standardizedFileURL : nil
    }

    func url(of id: String) -> URL? { Self.url(of: id, objects, parents, root) }

    private static func url(of id: String, _ objects: [String: Object], _ parents: [String: String], _ root: URL) -> URL? {
        var parts: [String] = [], current: String? = id, visited: Set<String> = []
        while let key = current, visited.insert(key).inserted, let object = objects[key] {
            let path = object["path"] as? String
            switch object["sourceTree"] as? String {
            case "<group>", nil: if let path { parts.insert(path, at: 0) }
            case "SOURCE_ROOT":
                if let path { parts.insert(path, at: 0) }
                return parts.reduce(root) { $0.appendingPathComponent($1) }.standardizedFileURL
            default: return nil
            }
            current = parents[key]
        }
        return parts.isEmpty ? nil : parts.reduce(root) { $0.appendingPathComponent($1) }.standardizedFileURL
    }

    /// Reads an `.xcconfig` file and the files it includes. Lines for one device or SDK only are skipped.
    private static func settingsFile(_ file: URL, inside scope: FileScope, _ warnings: inout [String], depth: Int = 0) -> [String: String] {
        guard scope.contains(file) else {
            warnings.append(outside(file.lastPathComponent))
            return [:]
        }
        guard depth < 8, let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let line = (line.range(of: "//").map { line[..<$0.lowerBound] } ?? line).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#include") {
                let name = line.split(separator: "\"").dropFirst().first.map(String.init) ?? ""
                result.merge(settingsFile(file.deletingLastPathComponent().appendingPathComponent(name), inside: scope, &warnings, depth: depth + 1)) { $1 }
            } else if let equals = line.firstIndex(of: "=") {
                let key = line[..<equals].trimmingCharacters(in: .whitespaces)
                if !key.isEmpty, !key.contains("[") { result[key] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces) }
            }
        }
        return result
    }

    private static func configuration(_ owner: Object, _ objects: [String: Object], debug: Bool = false) -> Object {
        let list = objects[owner["buildConfigurationList"] as? String ?? ""] ?? [:]
        let all = (list["buildConfigurations"] as? [String] ?? []).compactMap { objects[$0] }
        return all.first { $0["name"] as? String == (debug ? "Debug" : "Release") } ?? all.first ?? [:]
    }

    private static func settings(_ owner: Object, _ objects: [String: Object], debug: Bool = false) -> [String: String] {
        (configuration(owner, objects, debug: debug)["buildSettings"] as? Object ?? [:]).compactMapValues { value in
            value as? String ?? (value as? [String])?.joined(separator: " ")
        }
    }

    /// A build setting with `$(OTHER)` filled in, or nil if it is missing or uses something unknown.
    func setting(_ name: String, depth: Int = 0) -> String? {
        if name == "TARGET_NAME" { return targetName }
        if name == "SRCROOT" || name == "PROJECT_DIR" { return root.path }
        if name == "PRODUCT_NAME", settings[name] == nil { return targetName }
        guard depth < 8, let value = settings[name] else { return nil }
        return expand(value, depth: depth)
    }

    /// Fills in `$(inherited)` with the value from the level above.
    private static func inherit(_ old: String, _ new: String) -> String {
        new.replacingOccurrences(of: "$(inherited)", with: old).replacingOccurrences(of: "${inherited}", with: old)
            .trimmingCharacters(in: .whitespaces)
    }

    func expand(_ value: String, depth: Int = 0) -> String? {
        var result = value
        while let start = result.range(of: "$("), let end = result.range(of: ")", range: start.upperBound..<result.endIndex) {
            let parts = result[start.upperBound..<end.lowerBound].split(separator: ":")
            guard let name = parts.first, var text = setting(String(name), depth: depth + 1) else { return nil }
            if parts.contains("c99extidentifier") { text = Project.identifier(from: text) }
            if parts.contains("rfc1034identifier") { text = Project.identifier(from: text).replacingOccurrences(of: "_", with: "-") }
            result.replaceSubrange(start.lowerBound..<end.upperBound, with: text)
        }
        return result
    }
}

/// Reads the old text property list format that Xcode uses for `project.pbxproj`.
/// Foundation reads it on Apple systems only.
indirect enum OldPlist {
    case string(String), array([OldPlist]), dictionary([(String, OldPlist)])

    var value: Any {
        switch self {
        case .string(let text): return text
        case .array(let items): return items.map(\.value).allStrings ?? items.map(\.value)
        case .dictionary(let pairs):
            return Dictionary(pairs.map { ($0.0, $0.1.value) }, uniquingKeysWith: { $1 })
        }
    }

    struct Failure: Error {}

    static func parse(_ data: Data) throws -> OldPlist {
        var parser = Parser(text: [UInt8](data))
        let result = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.index == parser.text.count else { throw Failure() }
        return result
    }

    private struct Parser {
        let text: [UInt8]
        var index = 0

        mutating func skipSpace() {
            while index < text.count {
                if text[index] <= 0x20 { index += 1; continue }
                guard text[index] == UInt8(ascii: "/"), index + 1 < text.count else { return }
                if text[index + 1] == UInt8(ascii: "/") {
                    while index < text.count, text[index] != 0x0a { index += 1 }
                } else if text[index + 1] == UInt8(ascii: "*") {
                    index += 2
                    while index + 1 < text.count, !(text[index] == UInt8(ascii: "*") && text[index + 1] == UInt8(ascii: "/")) {
                        index += 1
                    }
                    index += 2
                } else { return }
            }
        }

        mutating func take(_ character: Character) throws {
            skipSpace()
            guard index < text.count, text[index] == character.asciiValue else { throw Failure() }
            index += 1
        }

        mutating func peek() throws -> UInt8 {
            skipSpace()
            guard index < text.count else { throw Failure() }
            return text[index]
        }

        mutating func value(depth: Int) throws -> OldPlist {
            guard depth < 64 else { throw Failure() }
            switch try peek() {
            case UInt8(ascii: "{"):
                index += 1
                var pairs: [(String, OldPlist)] = []
                while try peek() != UInt8(ascii: "}") {
                    let key = try string()
                    try take("=")
                    pairs.append((key, try value(depth: depth + 1)))
                    try take(";")
                }
                index += 1
                return .dictionary(pairs)
            case UInt8(ascii: "("):
                index += 1
                var items: [OldPlist] = []
                while try peek() != UInt8(ascii: ")") {
                    items.append(try value(depth: depth + 1))
                    if try peek() == UInt8(ascii: ",") { index += 1 }
                }
                index += 1
                return .array(items)
            default: return .string(try string())
            }
        }

        mutating func string() throws -> String {
            guard try peek() == UInt8(ascii: "\"") else {
                let start = index
                while index < text.count, text[index] > 0x20, !"{}()=;,\"".utf8.contains(text[index]) { index += 1 }
                guard index > start else { throw Failure() }
                return String(decoding: text[start..<index], as: UTF8.self)
            }
            index += 1
            var bytes: [UInt8] = []
            while index < text.count, text[index] != UInt8(ascii: "\"") {
                if text[index] == UInt8(ascii: "\\"), index + 1 < text.count {
                    index += 1
                    switch text[index] {
                    case UInt8(ascii: "n"): bytes.append(0x0a)
                    case UInt8(ascii: "t"): bytes.append(0x09)
                    default: bytes.append(text[index])
                    }
                } else {
                    bytes.append(text[index])
                }
                index += 1
            }
            guard index < text.count else { throw Failure() }
            index += 1
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}

private extension Array where Element == Any {
    var allStrings: [String]? {
        let strings = compactMap { $0 as? String }
        return strings.count == count ? strings : nil
    }
}
