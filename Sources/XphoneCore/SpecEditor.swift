import Foundation

/// The settings of an app that Xphone's own form can change.
public struct AppSettings: Equatable, Sendable {
    public var displayName: String, bundleIdentifier: String, version: String, buildNumber: String, deploymentTarget: String

    public init(_ project: Project) {
        displayName = project.displayName
        bundleIdentifier = project.bundleIdentifier
        version = project.version
        buildNumber = project.buildNumber
        deploymentTarget = project.deploymentTarget
    }

    /// Saves them where the project keeps its settings.
    public func save(in folder: URL) throws {
        switch Project.settingsPlace(of: folder) {
        case .xcodeProject:
            guard var editor = try ProjectEditor(folder) else { return }
            try editor.set(["INFOPLIST_KEY_CFBundleDisplayName": displayName, "PRODUCT_BUNDLE_IDENTIFIER": bundleIdentifier,
                            "MARKETING_VERSION": version, "CURRENT_PROJECT_VERSION": buildNumber, "IPHONEOS_DEPLOYMENT_TARGET": deploymentTarget])
        case .spec: try SpecEditor.save(self, in: folder)
        case .none: break
        }
    }
}

/// Changes settings in XcodeGen's `project.yml`, line by line, so that comments and everything else stay as they are.
struct SpecEditor {
    struct Failure: Error, LocalizedError {
        var errorDescription: String? { "project.yml sets this in a way that Xphone can't change safely. Change it in the file itself." }
    }

    private var lines: [String]
    var text: String { lines.joined(separator: "\n") }

    init(_ text: String) { lines = text.components(separatedBy: "\n") }

    static func save(_ new: AppSettings, in folder: URL) throws {
        let old = AppSettings(try Project.read(folder))
        guard new != old, let app = try Project.chosenApp(in: folder) else { return }
        let file = FileScope(folder).root.appendingPathComponent(app.file), before = try Data(contentsOf: file)
        var editor = SpecEditor(String(decoding: before, as: UTF8.self))
        // A target for several systems is called `App_iOS` here and `App` in the file.
        guard let target = [app.name, app.name.replacingOccurrences(of: "_iOS", with: "")].first(where: { editor.find(["targets", $0]) != nil }) else { throw Failure() }
        let own = ["targets", target]
        if new.displayName != old.displayName {
            try editor.set("INFOPLIST_KEY_CFBundleDisplayName", new.displayName, own, info: "CFBundleDisplayName")
        }
        if new.bundleIdentifier != old.bundleIdentifier { try editor.set("PRODUCT_BUNDLE_IDENTIFIER", new.bundleIdentifier, own) }
        if new.version != old.version { try editor.set("MARKETING_VERSION", new.version, own, info: "CFBundleShortVersionString") }
        if new.buildNumber != old.buildNumber { try editor.set("CURRENT_PROJECT_VERSION", new.buildNumber, own, info: "CFBundleVersion") }
        if new.deploymentTarget != old.deploymentTarget {
            try editor.set("IPHONEOS_DEPLOYMENT_TARGET", new.deploymentTarget, own,
                           others: [own + ["deploymentTarget", "iOS"], own + ["deploymentTarget"]], shared: ["options", "deploymentTarget", "iOS"])
        }
        try Data(editor.text.utf8).write(to: file, options: .atomic)
        // Something else in the file may win over the changed line, so the result is read back.
        guard (try? AppSettings(Project.read(folder))) == new else {
            try before.write(to: file, options: .atomic)
            throw Failure()
        }
    }

    /// Changes a build setting where it is set now, or adds it to the target.
    private mutating func set(_ key: String, _ value: String, _ target: [String], info: String? = nil, others: [[String]] = [], shared: [String]? = nil) throws {
        var places = [target + ["settings", "base", key], target + ["settings", key]] + others + [["settings", "base", key], ["settings", key]]
        if let shared { places.append(shared) }
        // A fixed value in the Info.plist part wins over settings.
        if let info, let place = find(target + ["info", "properties", info]), !lines[place.line].contains("$(") { places.insert(target + ["info", "properties", info], at: 0) }
        for place in places where find(place)?.isPlain == true { return try change(place, to: value) }
        if info == "CFBundleDisplayName", find(target + ["info", "properties"]) != nil { return try add(target + ["info", "properties", info!], value) }
        let isLong = ["base", "configs", "groups"].contains { find(target + ["settings", $0]) != nil }
        try add(target + (isLong || find(target + ["settings"]) == nil ? ["settings", "base", key] : ["settings", key]), value)
    }

    // MARK: Lines

    private struct Place { let line: Int, indent: Int, isPlain: Bool, isEmpty: Bool }

    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
    private static func isBlank(_ line: String) -> Bool {
        let content = line.trimmingCharacters(in: .whitespaces)
        return content.isEmpty || content.hasPrefix("#")
    }

    /// `key:` and where its value starts.
    private static func key(_ line: String) -> (name: String, value: String.Index)? {
        guard let match = line.range(of: "^ *(\"[^\"]*\"|'[^']*'|[^\"'#\\[{\\s-][^:#]*|-[^\\s:#][^:#]*):(?=\\s|$)", options: .regularExpression) else { return nil }
        let name = line[match].dropLast().trimmingCharacters(in: .whitespaces)
        return (name.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")), match.upperBound)
    }

    /// The value on a key's line, without the comment after it.
    private static func value(_ line: String, from start: String.Index) -> Range<String.Index> {
        let rest = line[start...]
        guard let first = rest.firstIndex(where: { $0 != " " && $0 != "\r" }), line[first] != "#" else { return start..<start }
        if line[first] == "\"" || line[first] == "'" {
            let end = line.range(of: line[first] == "'" ? "^'(?:[^']|'')*'" : "^\"(?:\\\\.|[^\"\\\\])*\"", options: .regularExpression, range: first..<line.endIndex)?.upperBound
            return first..<(end ?? line.endIndex)
        }
        var end = line.range(of: "\\s#", options: .regularExpression, range: first..<line.endIndex)?.lowerBound ?? line.endIndex
        while end > first, line[line.index(before: end)].isWhitespace { end = line.index(before: end) }
        return first..<end
    }

    private func find(_ path: [String]) -> Place? {
        var start = 0, least = 0, found: Place?
        for name in path {
            // The first line inside a map decides how far in its keys are.
            guard let first = lines[start...].firstIndex(where: { !Self.isBlank($0) && !$0.hasPrefix("---") }), Self.indent(lines[first]) >= least else { return nil }
            let margin = Self.indent(lines[first])
            found = nil
            for index in first..<lines.count where !Self.isBlank(lines[index]) {
                let depth = Self.indent(lines[index])
                if depth < margin { break }
                guard depth == margin, let (key, value) = Self.key(lines[index]), key == name else { continue }
                let range = Self.value(lines[index], from: value), content = lines[index][range]
                found = Place(line: index, indent: margin, isPlain: !content.isEmpty && !"&*|>[{!".contains(content.first!), isEmpty: content.isEmpty)
                break
            }
            guard let place = found else { return nil }
            (start, least) = (place.line + 1, place.indent + 1)
            if start >= lines.count, name != path.last { return nil }
        }
        return found
    }

    private mutating func change(_ path: [String], to value: String) throws {
        guard let place = find(path), let (_, start) = Self.key(lines[place.line]) else { throw Failure() }
        lines[place.line].replaceSubrange(Self.value(lines[place.line], from: start), with: Self.quoted(value))
    }

    /// Adds a value at the start of the nearest map that is there.
    private mutating func add(_ path: [String], _ value: String) throws {
        var known = path.count - 1
        while known > 0, find(Array(path.prefix(known))) == nil { known -= 1 }
        guard known > 0, let place = find(Array(path.prefix(known))), place.isEmpty else { throw Failure() }
        let next = lines[(place.line + 1)...].first { !Self.isBlank($0) }.map(Self.indent) ?? 0
        var margin = next > place.indent ? next : place.indent + 2, new: [String] = []
        let end = lines[place.line].hasSuffix("\r") ? "\r" : ""
        for name in path[known...].dropLast() {
            new.append(String(repeating: " ", count: margin) + name + ":" + end)
            margin += 2
        }
        new.append(String(repeating: " ", count: margin) + path.last! + ": " + Self.quoted(value) + end)
        lines.insert(contentsOf: new, at: place.line + 1)
    }

    private static func quoted(_ value: String) -> String {
        let isWord = value.range(of: "^[A-Za-z][A-Za-z0-9._-]*( [A-Za-z0-9._-]+)*$", options: .regularExpression) != nil
        let isSpecial = ["yes", "no", "on", "off", "true", "false", "null", "y", "n"].contains(value.lowercased())
        return isWord && !isSpecial ? value : AssetSymbols.quoted(value)
    }
}
