import Foundation

/// Changes an Xcode project file in place, touching only the lines it must, so that GitHub shows small changes.
public struct ProjectEditor {
    private let file: URL, folder: URL
    private var text: String
    private var project: XcodeProject

    /// Nil if the folder has no Xcode project. Its settings then come from `project.yml` or the folder's name.
    public init?(_ folder: URL) throws {
        guard let found = try Project.xcodeProject(in: folder), found.file.pathExtension == "xcodeproj" else { return nil }
        (file, project) = found
        self.folder = folder
        text = try String(contentsOf: file.appendingPathComponent("project.pbxproj"), encoding: .utf8)
    }

    /// Where the project file is in the folder.
    func path(in folder: URL) -> String { FileScope(folder).relative(file.appendingPathComponent("project.pbxproj").resolvingSymlinksInPath()) }

    private mutating func save() throws {
        // Never leave a project file that can't be read again.
        _ = try OldPlist.parse(Data(text.utf8))
        try Data(text.utf8).write(to: file.appendingPathComponent("project.pbxproj"), options: .atomic)
        project = try XcodeProject(file, in: folder, app: project.targetName)
    }

    // MARK: Settings

    /// Changes build settings of the app, for example `MARKETING_VERSION`, in every configuration.
    public mutating func set(_ settings: [String: String]) throws {
        let list = project.objects[project.objects[project.targetID]?["buildConfigurationList"] as? String ?? ""] ?? [:]
        for id in list["buildConfigurations"] as? [String] ?? [] {
            for (key, value) in settings.sorted(by: { $0.key < $1.key }) {
                guard let object = block(of: id), let start = text.range(of: #"buildSettings\s*=\s*\{"#, options: .regularExpression, range: object),
                      let end = closing(from: start.upperBound) else { throw CocoaError(.fileReadCorruptFile) }
                let line = "\(key) = \(Self.quoted(value));"
                let pattern = "(?<![A-Za-z0-9_])\"?\(NSRegularExpression.escapedPattern(for: key))\"?\\s*=\\s*(?:\"(?:\\\\.|[^\"\\\\])*\"|[^;\"]*);"
                if let old = text.range(of: pattern, options: .regularExpression, range: start.upperBound..<end) {
                    text.replaceSubrange(old, with: line)
                } else {
                    text.insert(contentsOf: "\n\t\t\t\t" + line, at: start.upperBound)
                }
            }
        }
        try save()
        try useSettings(of: ["CFBundleShortVersionString": "MARKETING_VERSION", "CFBundleVersion": "CURRENT_PROJECT_VERSION"]
            .filter { settings[$0.value] != nil })
    }

    /// Makes the app's own Info.plist take values from the settings, because a fixed value there would win over them.
    private func useSettings(of keys: [String: String]) throws {
        guard let path = project.setting("INFOPLIST_FILE"), let url = project.file(at: path) else { return }
        guard var info = try? String(contentsOf: url, encoding: .utf8) else { return }
        let old = info
        for (key, setting) in keys {
            if let place = info.range(of: "<key>\(key)</key>\\s*<string>[^<]*</string>", options: .regularExpression) {
                let value = info.range(of: "<string>[^<]*</string>", options: .regularExpression, range: place)!
                info.replaceSubrange(value, with: "<string>$(\(setting))</string>")
            }
        }
        if info != old { try Data(info.utf8).write(to: url, options: .atomic) }
    }

    // MARK: Files

    /// Puts a new file in the app. Folders that Xcode keeps in step with the disk need nothing.
    public mutating func add(_ url: URL) throws {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let isKnown = project.objects.contains { $0.value["isa"] as? String == "PBXFileReference" && same(project.url(of: $0.key), path) }
        guard !isKnown, !project.syncedFolders.contains(where: { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }) else { return }
        let root = file.deletingLastPathComponent().resolvingSymlinksInPath().path + "/"
        guard path.hasPrefix(root) else { return }
        let ext = url.pathExtension.lowercased(), isCode = ["swift", "c", "m", "mm", "cc", "cpp", "cxx"].contains(ext)
        let isPart = isCode || !["h", "hpp", "md", "txt", "plist", "entitlements", "pch", "xcconfig", "yml"].contains(ext)

        let reference = newID(), build = newID()
        let types = ["swift": "sourcecode.swift", "c": "sourcecode.c.c", "m": "sourcecode.c.objc", "mm": "sourcecode.cpp.objcpp",
                     "cpp": "sourcecode.cpp.cpp", "h": "sourcecode.c.h", "xcassets": "folder.assetcatalog", "png": "image.png", "json": "text.json"]
        var added = "\n\t\t\(reference) = {isa = PBXFileReference; lastKnownFileType = \(types[ext] ?? "text"); "
            + "name = \(Self.quoted(url.lastPathComponent)); path = \(Self.quoted(String(path.dropFirst(root.count)))); sourceTree = SOURCE_ROOT; };"
        if isPart { added += "\n\t\t\(build) = {isa = PBXBuildFile; fileRef = \(reference); };" }

        if isPart {
            let kind = isCode ? "PBXSourcesBuildPhase" : "PBXResourcesBuildPhase"
            let phases = project.objects[project.targetID]?["buildPhases"] as? [String] ?? []
            if let phase = phases.first(where: { project.objects[$0]?["isa"] as? String == kind }) {
                try insert(build, into: "files", of: phase)
            } else {
                let phase = newID()
                added += "\n\t\t\(phase) = {isa = \(kind); buildActionMask = 2147483647; files = (\(build), ); runOnlyForDeploymentPostprocessing = 0; };"
                try insert(phase, into: "buildPhases", of: project.targetID)
            }
        }
        if let group = project.objects[project.projectID]?["mainGroup"] as? String { try insert(reference, into: "children", of: group) }
        guard let start = text.range(of: #"\bobjects\s*=\s*\{"#, options: .regularExpression) else { throw CocoaError(.fileReadCorruptFile) }
        text.insert(contentsOf: added, at: start.upperBound)
        try save()
    }

    /// Takes a deleted file, or everything in a deleted folder, out of the project.
    public mutating func remove(_ url: URL) throws {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let references = Set(project.objects.compactMap { id, object -> String? in
            guard object["isa"] as? String == "PBXFileReference", let place = project.url(of: id)?.resolvingSymlinksInPath().path else { return nil }
            return place == path || place.hasPrefix(path + "/") ? id : nil
        })
        guard !references.isEmpty else { return }
        let builds = project.objects.filter { references.contains($0.value["fileRef"] as? String ?? "") }.map(\.key)
        for id in builds + references {
            if let object = block(of: id) {
                var end = object.upperBound
                if end < text.endIndex, text[end] == ";" { end = text.index(after: end) }
                text.removeSubrange(object.lowerBound..<end)
            }
            // What is left are mentions in lists.
            text = text.replacingOccurrences(of: "\\s*\\b\(id)\\b(?:\\s*/\\*[^*]*\\*/)?\\s*,?", with: "", options: .regularExpression)
        }
        try save()
    }

    // MARK: Text

    private func same(_ url: URL?, _ path: String) -> Bool { url?.resolvingSymlinksInPath().path == path }

    private func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24))
    }

    private mutating func insert(_ id: String, into list: String, of owner: String) throws {
        guard let object = block(of: owner),
              let start = text.range(of: "\\b\(list)\\s*=\\s*\\(", options: .regularExpression, range: object) else { throw CocoaError(.fileReadCorruptFile) }
        text.insert(contentsOf: "\n\t\t\t\t\(id),", at: start.upperBound)
    }

    /// From the id of an object to its closing brace.
    private func block(of id: String) -> Range<String.Index>? {
        let name = NSRegularExpression.escapedPattern(for: id)
        guard let start = text.range(of: "(?<![A-Za-z0-9_])\"?\(name)\"?(?:\\s*/\\*(?:[^*]|\\*(?!/))*\\*/)?\\s*=\\s*\\{", options: .regularExpression),
              let end = closing(from: start.upperBound) else { return nil }
        return start.lowerBound..<text.index(after: end)
    }

    /// The `}` that ends a block whose inside starts here.
    private func closing(from start: String.Index) -> String.Index? {
        var index = start, depth = 1
        while index < text.endIndex {
            switch text[index] {
            case "\"":
                index = text.index(after: index)
                while index < text.endIndex, text[index] != "\"" {
                    if text[index] == "\\" { index = text.index(after: index) }
                    index = text.index(after: index)
                }
            case "/" where text[index...].hasPrefix("/*"):
                guard let end = text.range(of: "*/", range: index..<text.endIndex) else { return nil }
                index = text.index(before: end.upperBound)
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
            guard index < text.endIndex else { return nil }
            index = text.index(after: index)
        }
        return nil
    }

    private static func quoted(_ value: String) -> String {
        let isPlain = !value.isEmpty && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._/".contains($0)) } && !value.contains("//")
        return isPlain ? value : AssetSymbols.quoted(value).replacingOccurrences(of: "\n", with: "\\n")
    }

    // MARK: Icon

    /// Puts a square 1024 × 1024 PNG in the project's asset catalog as the app icon.
    public static func setIcon(_ png: Data, in folder: URL) throws {
        let fm = FileManager.default
        var catalog: URL?, icon: URL?
        for case let url as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) ?? .init() {
            if url.pathExtension == "xcassets", catalog == nil { catalog = url }
            if url.lastPathComponent == "AppIcon.appiconset" { icon = url; break }
        }
        guard let target = icon ?? catalog?.appendingPathComponent("AppIcon.appiconset") else {
            throw FileScope.ScopeError.missing("Assets.xcassets")
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try png.write(to: target.appendingPathComponent("AppIcon.png"), options: .atomic)
        try Data("""
        {
          "images" : [ { "filename" : "AppIcon.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" } ],
          "info" : { "author" : "xcode", "version" : 1 }
        }

        """.utf8).write(to: target.appendingPathComponent("Contents.json"), options: .atomic)
    }
}
