import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A Swift package that a project or another package asks for.
struct PackageReference: Equatable, Sendable {
    enum Requirement: Equatable, Sendable {
        case exact(String), upToNextMajor(String), upToNextMinor(String), range(String, String), branch(String), revision(String)

        /// The newest of some version tags that fits.
        func newest(of tags: [String]) -> String? {
            let versions = tags.compactMap { tag in Version(tag).map { (tag, $0) } }.sorted { $0.1 < $1.1 }
            func pick(_ low: String, _ high: (Version) -> Version?) -> String? {
                guard let low = Version(low), let high = high(low) else { return nil }
                return versions.last { $0.1 >= low && $0.1 < high }?.0
            }
            switch self {
            case .exact(let text): return versions.first { $0.1 == Version(text) }?.0
            case .upToNextMajor(let text): return pick(text) { Version(major: $0.major + 1, minor: 0, patch: 0) }
            case .upToNextMinor(let text): return pick(text) { Version(major: $0.major, minor: $0.minor + 1, patch: 0) }
            case .range(let low, let high): return pick(low) { _ in Version(high) }
            case .branch, .revision: return nil
            }
        }
        /// Asks for one certain state of the code instead of a version.
        var isFixed: Bool {
            switch self {
            case .branch, .revision: return true
            default: return false
            }
        }
        /// In words, for messages.
        var text: String {
            switch self {
            case .exact(let version): return version
            case .upToNextMajor(let version): return "\(version) or newer, before the next major version"
            case .upToNextMinor(let version): return "\(version) or newer, before the next minor version"
            case .range(let low, let high): return "\(low) up to \(high)"
            case .branch(let name): return "the branch \(name)"
            case .revision(let commit): return "the commit \(commit.prefix(7))"
            }
        }
    }
    struct Version: Comparable {
        var major: Int, minor: Int, patch: Int
        init(major: Int, minor: Int, patch: Int) { (self.major, self.minor, self.patch) = (major, minor, patch) }
        /// Test versions such as `2.0.0-beta` don't count.
        init?(_ text: String) {
            let parts = (text.hasPrefix("v") ? String(text.dropFirst()) : text).split(separator: ".").map { Int($0) }
            guard (1...3).contains(parts.count), !parts.contains(nil) else { return nil }
            let numbers = parts.compactMap { $0 } + [0, 0]
            self.init(major: numbers[0], minor: numbers[1], patch: numbers[2])
        }
        static func < (a: Version, b: Version) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
    }
    enum Location: Equatable, Sendable { case folder(URL), link(String, Requirement) }

    let location: Location

    /// How other packages call it: the last part of its address.
    var identity: String {
        switch location {
        case .folder(let url): return url.lastPathComponent.lowercased()
        case .link(let link, _):
            let name = (link as NSString).lastPathComponent.lowercased()
            return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
        }
    }
}

/// The exact versions a project locked, from Xcode's `Package.resolved`.
struct PackagePins {
    struct Pin: Decodable {
        struct State: Decodable { let version: String?, branch: String?, revision: String? }
        let location: String?, repositoryURL: String?, state: State
    }
    private struct File: Decodable {
        struct Old: Decodable { let pins: [Pin] }
        let pins: [Pin]?, object: Old?
    }
    private var pins: [String: Pin.State] = [:]
    /// The file that was read, or the one Xcode would make.
    let file: URL

    /// A package's exact version, as it goes into the file.
    struct Lock: Equatable {
        let identity: String, link: String, revision: String, version: String?, branch: String?
        var requirement: PackageReference.Requirement { .revision(revision) }
    }

    /// Reads the files that belong to a project file. The project's own comes before that of a workspace beside it.
    init(for project: URL) {
        let folder = project.deletingLastPathComponent(), shared = "xcshareddata/swiftpm/Package.resolved"
        let spaces = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "xcworkspace" }.sorted { $0.path < $1.path }
        let files = [project.appendingPathComponent("project.xcworkspace/" + shared)] + spaces.map { $0.appendingPathComponent(shared) }
            + [folder.appendingPathComponent("Package.resolved")]
        self.file = files.first { FileManager.default.fileExists(atPath: $0.path) } ?? (project.pathExtension == "xcodeproj" ? files[0] : files.last!)
        for file in files {
            guard let data = try? Data(contentsOf: file), let found = try? JSONDecoder().decode(File.self, from: data) else { continue }
            for pin in found.pins ?? found.object?.pins ?? [] {
                let key = Self.key(pin.location ?? pin.repositoryURL ?? "")
                if pins[key] == nil { pins[key] = pin.state }
            }
        }
    }

    static func key(_ link: String) -> String {
        let link = link.lowercased().replacingOccurrences(of: "git@github.com:", with: "github.com/")
        let name = link.hasSuffix(".git") ? String(link.dropLast(4)) : link
        return name.split(separator: "/").suffix(2).joined(separator: "/")
    }

    /// Writes the versions in Xcode's form.
    func write(_ locks: [Lock]) throws {
        let list = locks.sorted { $0.identity < $1.identity }.map { lock -> [String: Any] in
            var state = ["revision": lock.revision]
            state["version"] = lock.version
            state["branch"] = lock.branch
            return ["identity": lock.identity, "kind": "remoteSourceControl", "location": lock.link, "state": state]
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["pins": list, "version": 2] as [String: Any], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: file, options: .atomic)
    }

    func lock(_ identity: String, _ link: String, _ requirement: PackageReference.Requirement) -> Lock? {
        guard let revision = pin(link, requirement)?.revision, let state = pins[Self.key(link)] else { return nil }
        return Lock(identity: identity, link: link, revision: revision, version: state.version, branch: state.branch)
    }

    /// The locked commit of a package and what to call it, unless the project now asks for something else.
    func pin(_ link: String, _ requirement: PackageReference.Requirement) -> (revision: String, name: String)? {
        guard let state = pins[Self.key(link)], let revision = state.revision else { return nil }
        let name = state.version ?? state.branch ?? String(revision.prefix(7))
        let fits: Bool
        switch requirement {
        case .branch(let wanted): fits = state.branch == wanted
        case .revision(let wanted): fits = revision.hasPrefix(wanted)
        case .exact(let wanted) where state.version == wanted: fits = true
        default: fits = state.version.map { requirement.newest(of: [$0]) != nil } ?? false
        }
        return fits ? (revision, name) : nil
    }
}

public enum PackageError: Error, LocalizedError, Equatable {
    case notDownloaded([String])
    case unreadable(String, String)
    case notOnGitHub(String)
    case noVersion(String)
    case missingProduct(String)
    case loop(String)
    /// Two packages ask for things that can't both be had.
    case conflict(String, String)

    public var errorDescription: String? {
        switch self {
        case .notDownloaded(let names): return "These packages aren't downloaded yet: \(names.joined(separator: ", "))."
        case .unreadable(let name, let why): return "The package \(name) can't be used: \(why)."
        case .notOnGitHub(let link): return "Only packages on GitHub can be downloaded, not \(link)."
        case .noVersion(let name): return "The package \(name) has no version that fits what the project asks for."
        case .missingProduct(let name): return "No package offers \(name)."
        case .loop(let name): return "The package target \(name) depends on itself."
        case .conflict(let name, let why): return "The package \(name) is wanted in two ways that don't fit together: \(why). Adding \(name) to the project itself settles it."
        }
    }
}

/// The parts of a `Package.swift` that a build needs. The file is Swift code that normally gets run; iOS can't do that,
/// so it is read as text. Manifests that work out their targets with code can't be understood this way.
struct PackageManifest {
    struct Target {
        var name: String, kind: String, path: String?, publicHeaders: String?
        var dependencies: [Dependency] = []
        var exclude: [String] = [], sources: [String] = [], resources: [(path: String, copied: Bool)] = []
        var swiftFlags: [String] = [], clangFlags: [String] = [], frameworks: [String] = []
    }
    enum Dependency: Equatable { case name(String), product(String, package: String?) }

    var name = ""
    var usesSwift6 = false
    var products: [String: [String]] = [:]
    var targets: [Target] = []
    var packages: [PackageReference] = []

    init(_ text: String, folder: URL) throws {
        let folderName = folder.lastPathComponent
        let first = text.split(whereSeparator: \.isNewline).first { $0.contains("swift-tools-version") } ?? ""
        let digits = first.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == "." }
        usesSwift6 = (Double(digits.split(separator: ".").prefix(2).joined(separator: ".")) ?? 5) >= 6

        guard let start = text.range(of: #"\bPackage\s*\("#, options: .regularExpression),
              let call = Expression.parse(String(text[start.lowerBound...])) , case .call(_, let arguments) = call else {
            throw PackageError.unreadable(folderName, "its Package.swift has an unusual form")
        }
        func argument(_ label: String, in list: [Expression.Argument]) -> Expression? { list.first { $0.label == label }?.value }
        func strings(_ value: Expression?) -> [String] { value?.items.compactMap(\.text) ?? [] }

        name = argument("name", in: arguments)?.text ?? folderName
        for item in argument("products", in: arguments)?.items ?? [] {
            guard case .call("library", let fields) = item, let name = argument("name", in: fields)?.text else { continue }
            products[name] = strings(argument("targets", in: fields))
        }
        for item in argument("dependencies", in: arguments)?.items ?? [] {
            guard case .call("package", let fields) = item else { continue }
            if let path = argument("path", in: fields)?.text {
                packages.append(PackageReference(location: .folder(folder.appendingPathComponent(path).standardizedFileURL)))
            } else if let link = argument("url", in: fields)?.text, let requirement = Self.requirement(fields) {
                packages.append(PackageReference(location: .link(link, requirement)))
            }
        }
        guard let list = argument("targets", in: arguments), case .array(let items) = list else {
            throw PackageError.unreadable(folderName, "its Package.swift works out its targets with code")
        }
        for item in items {
            guard case .call(let kind, let fields) = item, let name = argument("name", in: fields)?.text else {
                throw PackageError.unreadable(folderName, "its Package.swift works out its targets with code")
            }
            var target = Target(name: name, kind: kind, path: argument("path", in: fields)?.text,
                                publicHeaders: argument("publicHeadersPath", in: fields)?.text)
            target.exclude = strings(argument("exclude", in: fields))
            target.sources = strings(argument("sources", in: fields))
            for dependency in argument("dependencies", in: fields)?.items ?? [] {
                switch dependency {
                case .string(let name): target.dependencies.append(.name(name))
                case .call(let form, let inner):
                    guard let name = argument("name", in: inner)?.text, Self.applies(argument("condition", in: inner)) else { continue }
                    target.dependencies.append(form == "product"
                        ? .product(name, package: argument("package", in: inner)?.text?.lowercased()) : .name(name))
                default: break
                }
            }
            for resource in argument("resources", in: fields)?.items ?? [] {
                if case .call(let form, let inner) = resource, let path = inner.first?.value.text {
                    target.resources.append((path, form != "process"))
                }
            }
            func each(_ label: String, _ use: (String, String) -> Void) {
                for setting in argument(label, in: fields)?.items ?? [] {
                    guard case .call(let form, let inner) = setting else { continue }
                    if Self.applies(inner.dropFirst().last { $0.label == nil || $0.label == "condition" }?.value) {
                        use(form, inner.first?.value.text ?? "")
                    }
                }
            }
            each("swiftSettings") { form, value in
                switch form {
                case "define": target.swiftFlags += ["-D", value]
                case "enableUpcomingFeature": target.swiftFlags += ["-enable-upcoming-feature", value]
                case "enableExperimentalFeature": target.swiftFlags += ["-enable-experimental-feature", value]
                default: break
                }
            }
            for label in ["cSettings", "cxxSettings"] {
                each(label) { form, value in
                    if form == "define" { target.clangFlags += ["-D", value] }
                    if form == "headerSearchPath" { target.clangFlags += ["-I", "$TARGET/" + value] }
                }
            }
            each("linkerSettings") { form, value in if form == "linkedFramework" { target.frameworks.append(value) } }
            targets.append(target)
        }
    }

    private static func requirement(_ fields: [Expression.Argument]) -> PackageReference.Requirement? {
        for field in fields.dropFirst() {
            switch (field.label, field.value) {
            case ("from", let value): return value.text.map { .upToNextMajor($0) }
            case ("exact", let value): return value.text.map { .exact($0) }
            case ("branch", let value): return value.text.map { .branch($0) }
            case ("revision", let value): return value.text.map { .revision($0) }
            case (nil, .range(let low, let high, let closed)):
                guard closed, let top = PackageReference.Version(high) else { return .range(low, high) }
                return .range(low, "\(top.major).\(top.minor).\(top.patch + 1)")
            case (nil, .call(let form, let inner)):
                let value = inner.first?.value.text ?? ""
                switch form {
                case "upToNextMinor": return .upToNextMinor(value)
                case "exact": return .exact(value)
                case "branch": return .branch(value)
                case "revision": return .revision(value)
                default: return .upToNextMajor(value)
                }
            default: continue
            }
        }
        return nil
    }

    /// Whether a `.when(platforms: …)` condition includes iOS.
    private static func applies(_ condition: Expression?) -> Bool {
        guard case .call("when", let fields)? = condition else { return true }
        if case .call("debug", _)? = fields.first(where: { $0.label == "configuration" })?.value { return false }
        guard let platforms = fields.first(where: { $0.label == "platforms" })?.value.items else { return true }
        return platforms.contains { if case .call("iOS", _) = $0 { return true } else { return false } }
    }

    /// Just enough of Swift's expressions for the lists and calls in a manifest.
    indirect enum Expression {
        struct Argument { let label: String?, value: Expression }
        case string(String), array([Expression]), call(String, [Argument]), range(String, String, closed: Bool), other

        var text: String? { if case .string(let text) = self { return text } else { return nil } }
        var items: [Expression] { if case .array(let items) = self { return items } else { return [] } }

        static func parse(_ text: String) -> Expression? {
            var reader = Reader(text: Array(text))
            return try? reader.value()
        }

        private struct Reader {
            struct Failure: Error {}
            let text: [Character]
            var index = 0

            mutating func skip() {
                while index < text.count {
                    if text[index].isWhitespace { index += 1 }
                    else if starts("//") { while index < text.count, !text[index].isNewline { index += 1 } }
                    else if starts("/*") { index += 2; while index < text.count, !starts("*/") { index += 1 }; index += 2 }
                    else { return }
                }
            }
            func starts(_ word: String) -> Bool {
                index + word.count <= text.count && zip(text[index...], word).allSatisfy { $0 == $1 }
            }
            mutating func peek() throws -> Character {
                skip()
                guard index < text.count else { throw Failure() }
                return text[index]
            }
            mutating func string() throws -> String {
                index += 1
                var result = ""
                while index < text.count, text[index] != "\"" {
                    if text[index] == "\\" { index += 1; if index < text.count, text[index] == "(" { throw Failure() } }
                    guard index < text.count, !text[index].isNewline else { throw Failure() }
                    result.append(text[index])
                    index += 1
                }
                index += 1
                return result
            }
            mutating func value() throws -> Expression {
                let first = try peek()
                var result: Expression
                if first == "\"" {
                    let low = try string()
                    skip()
                    guard starts("..<") || starts("...") else { return .string(low) }
                    let closed = starts("...")
                    index += 3
                    guard try peek() == "\"" else { throw Failure() }
                    return .range(low, try string(), closed: closed)
                } else if first == "[" {
                    index += 1
                    var items: [Expression] = []
                    while try peek() != "]" {
                        items.append(try value())
                        if try peek() == "," { index += 1 }
                    }
                    index += 1
                    result = .array(items)
                } else if first == "." || first == "_" || first.isLetter {
                    var name = ""
                    repeat {
                        if text[index] == "." { index += 1; name = "" }
                        while index < text.count, text[index].isLetter || text[index].isNumber || text[index] == "_" {
                            name.append(text[index])
                            index += 1
                        }
                    } while index < text.count && text[index] == "."
                    var arguments: [Argument] = []
                    skip()
                    if index < text.count, text[index] == "(" {
                        index += 1
                        while try peek() != ")" {
                            arguments.append(Argument(label: label(), value: try value()))
                            if try peek() == "," { index += 1 }
                        }
                        index += 1
                    }
                    result = .call(name, arguments)
                } else if first.isNumber {
                    while index < text.count, text[index].isNumber || text[index] == "." { index += 1 }
                    result = .other
                } else {
                    throw Failure()
                }
                skip()
                // `[…] + […]` and the like: something is worked out here, so the value isn't known.
                while index < text.count, "+?:".contains(text[index]) {
                    index += 1
                    _ = try value()
                    result = .other
                    skip()
                }
                return result
            }
            mutating func label() -> String? {
                skip()
                var end = index
                while end < text.count, text[end].isLetter || text[end].isNumber || text[end] == "_" { end += 1 }
                guard end > index, end < text.count, text[end] == ":" else { return nil }
                defer { index = end + 1 }
                return String(text[index..<end])
            }
        }
    }
}

/// Finds and downloads the packages of a project. They are kept in the project's hidden `.xphone` folder.
public struct PackageStore: Sendable {
    let folder: URL
    private let scope: FileScope
    let token: String?
    let http: HTTP?

    public init(project: URL, token: String? = nil, http: HTTP? = nil) {
        folder = project.appendingPathComponent(".xphone/Packages")
        scope = FileScope(project)
        self.token = token
        self.http = http
    }

    /// Where a package is, or goes. Never outside the project's folder.
    func location(of package: PackageReference) throws -> URL {
        if case .folder(let url) = package.location {
            guard scope.contains(url) else { throw PackageError.unreadable(url.lastPathComponent, "it is outside the project's folder") }
            return url
        }
        // The name comes from the address, so it must be a plain folder name.
        guard !package.identity.isEmpty, !package.identity.hasPrefix("."), !package.identity.contains("/") else {
            throw PackageError.unreadable(package.identity, "its address has an unusual form")
        }
        return folder.appendingPathComponent(package.identity)
    }

    private func manifest(at url: URL) throws -> PackageManifest {
        // Packages can carry a second manifest for newer Swift versions.
        let names = ["Package@swift-6.3.swift", "Package@swift-6.2.swift", "Package@swift-6.1.swift", "Package@swift-6.0.swift", "Package.swift"]
        guard let file = names.map(url.appendingPathComponent).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw PackageError.unreadable(url.lastPathComponent, "it has no Package.swift")
        }
        return try PackageManifest(String(contentsOf: file, encoding: .utf8), folder: url)
    }

    /// Downloads what is missing, including the packages that packages need, and locks their versions as Xcode does.
    /// `newest` looks for newer versions instead of using the locked ones. Gives whether a version changed.
    @discardableResult
    public func download(for project: URL, newest: Bool = false, progress: @Sendable (String) -> Void = { _ in }) async throws -> Bool {
        guard let (file, xcode) = try Project.xcodeProject(in: project) else { return false }
        let pins = PackagePins(for: file)
        typealias Wish = (rule: PackageReference.Requirement, by: String)
        // What each package is wanted as. A wish that comes up late can rule out the version taken before, and then
        // everything is gone through again with that wish known from the start.
        var wishes: [String: [Wish]] = [:], round = 0
        var waiting: [(package: PackageReference, by: String?)] = [], links: [String: (link: String?, by: String?)] = [:]
        var locks: [PackagePins.Lock] = [], hasNew = false
        func start() { (waiting, links, locks, hasNew, round) = (xcode.packages.map { ($0, nil) }, [:], [], false, round + 1) }
        start()
        while !waiting.isEmpty {
            try Task.checkCancellation()
            let (package, by) = waiting.removeFirst(), name = package.identity
            if let known = links[name] {
                guard case .link(let link, let rule) = package.location, let first = known.link else { continue }
                let isSame = PackagePins.key(link) == PackagePins.key(first)
                // A copy, a branch or a commit that the project itself chose stands, as in Xcode.
                if known.by == nil, !isSame || wishes[name]?.first?.rule.isFixed == true { continue }
                guard isSame else {
                    throw PackageError.conflict(name, "\(known.by ?? "") takes it from \(first), and \(by ?? "") from \(link)")
                }
                let lock = locks.first { $0.identity == name }
                let isMet = lock?.version.map { rule.newest(of: [$0]) != nil } ?? (rule == wishes[name]?.first?.rule)
                if isMet { continue }
                let all = (wishes[name] ?? []) + [(rule, by ?? "the project")]
                guard round < 30, !all.contains(where: \.rule.isFixed) else {
                    throw PackageError.conflict(name, all.map { "\($0.by) needs \($0.rule.text)" }.joined(separator: ", and "))
                }
                wishes[name] = all
                start()
                continue
            }
            if case .link(let link, let rule) = package.location {
                links[name] = (link, by)
                if wishes[name] == nil { wishes[name] = [(rule, by ?? "the project")] }
            } else { links[name] = (nil, by) }
            let target = try location(of: package)
            if case .link(let link, let wanted) = package.location {
                let all = wishes[name] ?? [], locked = pins.lock(name, link, wanted)
                // A locked version counts only if it suits everyone.
                let suits = all.count < 2 || locked?.version.map { version in all.allSatisfy { $0.rule.newest(of: [version]) != nil } } == true
                let known = newest || !suits ? nil : locked
                if known == nil { progress("Looking for the version of \(package.identity)") }
                let lock = try await known.orElse { try await resolve(package.identity, link, all) }
                if known == nil, lock != pins.lock(package.identity, link, wanted) { hasNew = true }
                locks.append(lock)
                if !isCurrent(target, link, lock.requirement) {
                    progress("Downloading \(package.identity) \(lock.version ?? lock.branch ?? String(lock.revision.prefix(7)))"
                        + (known == nil ? "" : ", the version the project locked"))
                    try await fetch(package.identity, link, lock.requirement, to: target)
                }
            }
            waiting += try manifest(at: target).packages.map { ($0, name) }
        }
        if hasNew { try pins.write(locks) }
        return hasNew
    }

    /// Whether the project uses packages from GitHub.
    public static func hasPackages(_ project: URL) -> Bool {
        let packages = (try? Project.xcodeProject(in: project))??.project.packages ?? []
        return packages.contains { if case .link = $0.location { return true } else { return false } }
    }

    private func note(_ link: String, _ requirement: PackageReference.Requirement) -> String { "\(link)\n\(requirement)" }
    private func noteFile(_ target: URL) -> URL { target.appendingPathComponent(".xphone-source") }
    private func isCurrent(_ target: URL, _ link: String, _ requirement: PackageReference.Requirement) -> Bool {
        (try? String(contentsOf: noteFile(target), encoding: .utf8)) == note(link, requirement)
    }

    /// Gets something about a package's repository from GitHub.
    private func get(_ path: String, _ identity: String, _ link: String) async throws -> Data {
        guard let (owner, repo) = try? GitHubSync.parse(link.replacingOccurrences(of: "git@github.com:", with: "github.com/")), let http else {
            throw PackageError.notOnGitHub(link)
        }
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/\(path)") else { throw PackageError.noVersion(identity) }
        var request = URLRequest(url: url)
        request.setValue("Xphone", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await http(request)
        guard response.statusCode == 200 else { throw GitHubSync.SyncError.service(response.statusCode, "downloading \(identity)") }
        return data
    }

    /// Finds the exact commit that a project's wish means now.
    private func resolve(_ identity: String, _ link: String, _ wishes: [(rule: PackageReference.Requirement, by: String)]) async throws -> PackagePins.Lock {
        guard let requirement = wishes.first?.rule else { throw PackageError.noVersion(identity) }
        struct Commit: Decodable { let sha: String }
        func commit(_ name: String) async throws -> String {
            guard let escaped = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { throw PackageError.noVersion(identity) }
            let data = try await get("commits/\(escaped)", identity, link)
            return try JSONDecoder().decode(Commit.self, from: data).sha
        }
        switch requirement {
        case .revision(let name): return .init(identity: identity, link: link, revision: try await commit(name), version: nil, branch: nil)
        case .branch(let name): return .init(identity: identity, link: link, revision: try await commit(name), version: nil, branch: name)
        default:
            struct Tag: Decodable { let name: String, commit: Commit }
            var tags: [Tag] = []
            for page in 1...10 {
                let next = try JSONDecoder().decode([Tag].self, from: await get("tags?per_page=100&page=\(page)", identity, link))
                tags += next
                if next.count < 100 { break }
            }
            let fitting = tags.map(\.name).filter { name in wishes.dropFirst().allSatisfy { $0.rule.newest(of: [name]) != nil } }
            guard let best = requirement.newest(of: fitting) else {
                if wishes.count < 2 { throw PackageError.noVersion(identity) }
                throw PackageError.conflict(identity, wishes.map { "\($0.by) needs \($0.rule.text)" }.joined(separator: ", and "))
            }
            guard let tag = tags.first(where: { $0.name == best }),
                  let number = PackageReference.Version(best) else { throw PackageError.noVersion(identity) }
            return .init(identity: identity, link: link, revision: tag.commit.sha, version: "\(number.major).\(number.minor).\(number.patch)", branch: nil)
        }
    }

    private func fetch(_ identity: String, _ link: String, _ requirement: PackageReference.Requirement, to target: URL) async throws {
        guard case .revision(let commit) = requirement else { throw PackageError.noVersion(identity) }
        let fm = FileManager.default, staging = folder.appendingPathComponent(".new-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let archive = staging.appendingPathComponent("package.zip")
        try await get("zipball/\(commit)", identity, link).write(to: archive)
        let unpacked = try Unzip.unpack(archive, to: staging.appendingPathComponent("files"))
        try Data(note(link, requirement).utf8).write(to: noteFile(unpacked))
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: unpacked, to: target)
    }

    /// The package targets behind some products, each after the ones it needs.
    func modules(for products: [String], from references: [PackageReference], deploymentTarget: String) throws -> [Project] {
        var manifests: [(identity: String, folder: URL, manifest: PackageManifest)] = [], missing: [String] = []
        var waiting = references, seen: Set<String> = []
        while !waiting.isEmpty {
            let reference = waiting.removeFirst()
            guard seen.insert(reference.identity).inserted else { continue }
            let place = try location(of: reference)
            guard FileManager.default.fileExists(atPath: place.path) else { missing.append(reference.identity); continue }
            let manifest = try manifest(at: place)
            manifests.append((reference.identity, place, manifest))
            waiting += manifest.packages
        }
        guard missing.isEmpty else { throw PackageError.notDownloaded(missing) }

        var result: [Project] = [], open: Set<String> = []
        func add(target name: String, of package: (identity: String, folder: URL, manifest: PackageManifest)) throws {
            guard !result.contains(where: { $0.name == name }) else { return }
            guard open.insert(name).inserted else { throw PackageError.loop(name) }
            defer { open.remove(name) }
            guard let target = package.manifest.targets.first(where: { $0.name == name }) else { throw PackageError.missingProduct(name) }
            guard target.kind == "target" else {
                let why = ["macro": "it has a Swift macro, which iOS can't run", "plugin": "it has a build plug-in, which iOS can't run",
                           "binaryTarget": "\(name) is ready-made, and only source code can be built"][target.kind]
                throw PackageError.unreadable(package.manifest.name, why ?? "\(name) isn't a library")
            }
            for dependency in target.dependencies {
                switch dependency {
                case .name(let other):
                    if package.manifest.targets.contains(where: { $0.name == other }) { try add(target: other, of: package) }
                    else { try add(product: other, from: nil) }
                case .product(let other, let identity): try add(product: other, from: identity)
                }
            }
            result.append(try Project(packageTarget: target, manifest: package.manifest, folder: package.folder, deploymentTarget: deploymentTarget))
        }
        func add(product name: String, from identity: String?) throws {
            guard let package = manifests.first(where: { $0.identity == identity && $0.manifest.products[name] != nil })
                    ?? manifests.first(where: { $0.manifest.products[name] != nil }) else { throw PackageError.missingProduct(name) }
            for target in package.manifest.products[name] ?? [] { try add(target: target, of: package) }
        }
        for product in products { try add(product: product, from: nil) }
        return result
    }
}

private extension Optional {
    func orElse(_ other: () async throws -> Wrapped) async throws -> Wrapped {
        if let self { return self }
        return try await other()
    }
}
