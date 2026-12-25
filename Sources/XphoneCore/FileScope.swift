import Foundation

/// File access that can't leave one folder. The terminal and the assistant both work through this.
public struct FileScope: Equatable, Sendable {
    public enum ScopeError: Error, LocalizedError, Equatable {
        case outside(String), missing(String), notText(String), exists(String), isFolder(String)
        case editNotFound(String), editNotUnique(String, Int)
        public var errorDescription: String? {
            switch self {
            case .outside(let path): return "\(path) is outside this folder."
            case .missing(let path): return "\(path) doesn't exist."
            case .notText(let path): return "\(path) isn't a text file."
            case .exists(let path): return "\(path) already exists."
            case .isFolder(let path): return "\(path) is a folder."
            case .editNotFound(let path): return "The text to replace isn't in \(path)."
            case .editNotUnique(let path, let count):
                return "The text to replace is in \(path) \(count) times. Include more of the lines around it."
            }
        }
    }

    public let root: URL
    private var fm: FileManager { .default }

    public init(_ root: URL) { self.root = root.standardizedFileURL.resolvingSymlinksInPath() }

    /// Turns a path into a place inside the folder. `/` means the folder itself, not the iPhone's own files.
    public func resolve(_ path: String, from folder: String = "") throws -> URL {
        var parts = path.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for part in path.split(separator: "/").map(String.init) where part != "." && part != "~" {
            if part == ".." {
                guard !parts.isEmpty else { throw ScopeError.outside(path) }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        let url = parts.reduce(root) { $0.appendingPathComponent($1) }
        // A link inside the folder could still point out of it.
        var existing = url
        while existing.path.count > root.path.count, !fm.fileExists(atPath: existing.path) {
            if (try? fm.destinationOfSymbolicLink(atPath: existing.path)) != nil { throw ScopeError.outside(path) }
            existing.deleteLastPathComponent()
        }
        let real = existing.resolvingSymlinksInPath().path
        guard real == root.path || real.hasPrefix(root.path + "/") else { throw ScopeError.outside(path) }
        return url
    }

    /// Whether a file or folder is inside this one, also after following links.
    public func contains(_ url: URL) -> Bool {
        let path = relative(url)
        return !path.hasPrefix("/") && (try? resolve(path)) != nil
    }

    /// The path as the person sees it, without the folder in front.
    public func relative(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        if path == root.path { return "" }
        for base in [root.path, root.path.replacingOccurrences(of: "/private/var/", with: "/var/")]
        where path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        return path
    }

    public func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }

    public func children(of folder: URL, hidden: Bool = false) throws -> [URL] {
        try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                   options: hidden ? [] : [.skipsHiddenFiles])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Every file below a folder. Doesn't follow links, so it can't loop or leave the folder.
    public func files(in folder: URL, hidden: Bool = false) throws -> [URL] {
        try children(of: folder, hidden: hidden).flatMap { url -> [URL] in
            if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { return [] }
            return isFolder(url) ? try files(in: url, hidden: hidden) : [url]
        }
    }

    // MARK: Text

    public func text(of url: URL) throws -> String {
        let path = relative(url)
        guard fm.fileExists(atPath: url.path) else { throw ScopeError.missing(path) }
        guard !isFolder(url) else { throw ScopeError.isFolder(path) }
        let data = try Data(contentsOf: url)
        guard !data.prefix(8192).contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ScopeError.notText(path)
        }
        return text
    }

    public func write(_ text: String, to url: URL) throws {
        guard !isFolder(url) else { throw ScopeError.isFolder(relative(url)) }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    /// Replaces text that appears exactly once.
    public func replace(_ old: String, with new: String, in url: URL) throws {
        let text = try text(of: url)
        let count = old.isEmpty ? 0 : text.components(separatedBy: old).count - 1
        guard count > 0 else { throw ScopeError.editNotFound(relative(url)) }
        guard count == 1 else { throw ScopeError.editNotUnique(relative(url), count) }
        try write(text.replacingOccurrences(of: old, with: new), to: url)
    }

    public struct Match: Equatable, Sendable {
        public let path: String, line: Int, text: String
    }

    /// Lines that contain some text, in the text files below a folder.
    public func search(_ text: String, in start: URL, ignoringCase: Bool = true, limit: Int = 200) throws -> [Match] {
        var matches: [Match] = []
        for file in isFolder(start) ? try files(in: start) : [start] {
            guard let content = try? self.text(of: file) else { continue }
            for (index, line) in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated()
            where line.range(of: text, options: ignoringCase ? .caseInsensitive : []) != nil {
                matches.append(Match(path: relative(file), line: index + 1, text: String(line.prefix(300))))
                if matches.count == limit { return matches }
            }
        }
        return matches
    }
}
