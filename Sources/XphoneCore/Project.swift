import Foundation

/// A folder of Swift files, read into what a build needs.
public struct Project: Equatable, Sendable {
    public var name: String
    public var bundleIdentifier: String
    public var deploymentTarget: String
    public var swiftFiles: [URL]
    /// Files copied into the app as they are, with their place inside the app.
    public var resources: [Resource]
    public var infoPlist: URL?
    /// Things found in the folder that the built app will be missing.
    public var warnings: [String]

    public struct Resource: Equatable, Sendable {
        public let source: URL
        public let path: String
    }

    /// The Swift module and executable name: the project name with only letters, digits and underscores.
    public var moduleName: String { Self.identifier(from: name) }

    public var hasMainFile: Bool { swiftFiles.contains { $0.lastPathComponent == "main.swift" } }

    static let skippedDirectories: Set<String> = [
        "Tests", "UITests", ".build", ".git", "Pods", "Carthage", "DerivedData", "build",
    ]
    static let skippedSuffixes = [".xcodeproj", ".xcworkspace", ".playground"]
    /// Source files that would silently change the app if they were left out.
    static let unsupportedSources: Set<String> = ["c", "m", "mm", "cc", "cpp", "cxx", "s", "metal"]
    /// Files that need Apple tools that don't run on iPhone.
    static let needsAppleTool = [
        "xcassets": "asset catalog", "storyboard": "storyboard", "xib": "xib",
        "xcdatamodeld": "Core Data model", "xcstrings": "string catalog",
    ]
    static let ignoredExtensions: Set<String> = ["md", "entitlements", "h", "modulemap", "xcconfig", "resolved", "yml"]

    public static func read(
        _ folder: URL, name: String? = nil, bundleIdentifier: String? = nil, deploymentTarget: String = "16.0"
    ) throws -> Project {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let projectName = name ?? root.lastPathComponent
        let identifier = Self.identifier(from: projectName)
        guard identifier.contains(where: \.isLetter) else { throw BuildError.invalidName(projectName) }

        var project = Project(
            name: projectName,
            bundleIdentifier: bundleIdentifier ?? "com.xphone.\(identifier.replacingOccurrences(of: "_", with: "-"))",
            deploymentTarget: deploymentTarget, swiftFiles: [], resources: [], infoPlist: nil, warnings: [])
        var unsupported: [String] = []
        try project.scan(root, relative: "", unsupported: &unsupported)

        guard unsupported.isEmpty else { throw BuildError.unsupportedFiles(unsupported) }
        guard !project.swiftFiles.isEmpty else { throw BuildError.noSwiftFiles }
        guard try project.hasMainFile || project.hasMainAttribute() else { throw BuildError.noEntryPoint }
        return project
    }

    private mutating func scan(_ directory: URL, relative: String, unsupported: inout [String]) throws {
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let file = entry.lastPathComponent
            let path = relative.isEmpty ? file : relative + "/" + file
            let ext = entry.pathExtension.lowercased()

            if let kind = Self.needsAppleTool[ext] {
                warnings.append("\(path) was left out: this \(kind) can't be compiled on iPhone yet.")
                continue
            }
            if try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                if Self.skippedDirectories.contains(file) || Self.skippedSuffixes.contains(where: file.hasSuffix)
                    || file.hasSuffix("Tests") { continue }
                try scan(entry, relative: path, unsupported: &unsupported)
            } else if ext == "swift" {
                if file != "Package.swift" { swiftFiles.append(entry) }
            } else if Self.unsupportedSources.contains(ext) {
                unsupported.append(path)
            } else if file == "Info.plist" {
                infoPlist = infoPlist ?? entry
            } else if !Self.ignoredExtensions.contains(ext) {
                // iOS looks for resources at the top of the app, except .lproj folders.
                let parent = (relative as NSString).lastPathComponent
                let destination = parent.hasSuffix(".lproj") ? parent + "/" + file : file
                if resources.contains(where: { $0.path == destination }) {
                    warnings.append("\(path) was left out: another file is already called \(destination).")
                } else {
                    resources.append(Resource(source: entry, path: destination))
                }
            }
        }
    }

    private func hasMainAttribute() throws -> Bool {
        try swiftFiles.contains { url in
            try String(contentsOf: url, encoding: .utf8).split(separator: "\n").contains { line in
                let text = line.trimmingCharacters(in: .whitespaces)
                return ["@main", "@UIApplicationMain"].contains { text == $0 || text.hasPrefix($0 + " ") }
            }
        }
    }

    static func identifier(from name: String) -> String {
        var result = String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        if result.first?.isNumber == true { result = "_" + result }
        return result
    }
}
