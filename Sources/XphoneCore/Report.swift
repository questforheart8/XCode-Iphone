import Foundation

/// Something Xphone can send to GitHub for Claude to work on. The person reads it before it goes.
public struct Report: Sendable, Equatable {
    /// The part to read, in Markdown.
    public var text: String
    /// Everything the compiler or the app said.
    public var log: String

    /// Which code the report is about.
    public struct Source: Sendable, Equatable {
        public let branch: String, commit: String
        /// Files that differ from GitHub's.
        public let unsent: [String]
    }

    public struct Versions: Sendable {
        /// For example "iOS 26.5, iPhone17,1, Xphone 0.1".
        let device: String
        public init(device: String) { self.device = device }
    }

    public static func build(_ project: URL, error: Error?, warnings: [String], log: String, source: Source?, versions: Versions) -> Report {
        var lines: [String] = []
        switch error as? BuildError {
        case .compileFailed(let diagnostics, _)?:
            let errors = diagnostics.filter { $0.severity == .error }
            let scope = FileScope(project)
            lines = errors.prefix(100).map { "- `\(scope.relative(URL(fileURLWithPath: $0.file))):\($0.line):\($0.column)` \($0.message)" }
            if errors.isEmpty { lines = fenced(log) }
            if errors.count > 100 { lines.append("- and \(errors.count - 100) more errors") }
        case .linkFailed(let message, _)?: lines = fenced(message)
        default: lines = [error?.localizedDescription ?? "The build worked."]
        }
        if !warnings.isEmpty { lines += ["", "Warnings:", ""] + warnings.prefix(50).map { "- \($0)" } }
        return make(error == nil ? "Build worked in Xphone" : "Build failed in Xphone", lines, log: log,
                    source: source, versions: versions, project: project)
    }

    /// `log` is what the app printed, if there is any.
    public static func crash(_ crash: CrashReport, log: String, source: Source?, versions: Versions, project: URL) -> Report {
        make("\(crash.app) crashed", crash.lines, log: log, source: source, versions: versions, project: project)
    }

    public static func run(log: String, source: Source?, versions: Versions, project: URL) -> Report {
        make("Messages from the app", fenced(log), log: log, source: source, versions: versions, project: project)
    }

    /// The end of a long text, in a block that shows it as it is.
    private static func fenced(_ text: String) -> [String] { ["````", String(text.suffix(6000)), "````"] }

    private static func make(_ title: String, _ lines: [String], log: String, source: Source?, versions: Versions, project: URL) -> Report {
        var facts = ["Xphone compiles on an iPhone with Swift \(SDKStore.swiftVersion) and the iOS \(SDKStore.neededVersion) SDK. "
            + "Swift macros, storyboards and build scripts don't work there.", "", "- \(versions.device)"]
        if let source {
            facts.append("- Branch `\(source.branch)`, commit `\(source.commit.prefix(10))`")
            if !source.unsent.isEmpty {
                facts.append("- Edited on the phone and not on GitHub yet: "
                    + source.unsent.prefix(30).map { "`\($0)`" }.joined(separator: ", "))
            }
        }
        let text = (["# \(title)", ""] + lines + ["", "## About this build", ""] + facts).joined(separator: "\n") + "\n"
        return Report(text: hidingFolders(text, project), log: hidingFolders(log, project))
    }

    /// Shortens paths to the project. Folders on the phone are nobody's business.
    static func hidingFolders(_ text: String, _ project: URL) -> String {
        let paths = [project.resolvingSymlinksInPath().path, project.path].map { $0 + "/" }
        let short = paths.reduce(text) { $0.replacingOccurrences(of: "/private" + $1, with: "").replacingOccurrences(of: $1, with: "") }
        return short.replacingOccurrences(of: #"(?:/private)?/var/(?:[^\s:'"`]*/)?"#, with: "", options: .regularExpression)
    }
}

/// A crash file from iPhone Settings (`.ips`): one line of JSON about the file, then the crash itself as JSON.
public struct CrashReport: Sendable, Equatable {
    public let app: String, bundleIdentifier: String
    /// What to read, in Markdown.
    public let lines: [String]

    private struct File: Decodable {
        struct Bundle: Decodable { let CFBundleIdentifier: String?, CFBundleShortVersionString: String? }
        struct Exception: Decodable { let type: String?, signal: String?, subtype: String? }
        struct Termination: Decodable { let namespace: String?, indicator: String?, reasons: [String]? }
        struct Frame: Decodable { let imageIndex: Int?, imageOffset: Int?, symbol: String?, symbolLocation: Int?, sourceFile: String?, sourceLine: Int? }
        struct Thread: Decodable { let frames: [Frame]?, triggered: Bool? }
        struct Image: Decodable { let name: String? }
        struct System: Decodable { let train: String? }
        let procName: String?, bundleInfo: Bundle?, exception: Exception?, termination: Termination?
        let faultingThread: Int?, threads: [Thread]?, usedImages: [Image]?, osVersion: System?, captureTime: String?
        let asi: [String: [String]]?, lastExceptionBacktrace: [Frame]?
    }

    public enum CrashError: Error, LocalizedError {
        case notACrash
        public var errorDescription: String? { "This isn't an iPhone crash file. Choose one that starts with your app's name and ends in .ips." }
    }

    public init(_ data: Data) throws {
        guard let end = data.firstIndex(of: UInt8(ascii: "\n")),
              let file = try? JSONDecoder().decode(File.self, from: data[data.index(after: end)...]), file.threads != nil
        else { throw CrashError.notACrash }
        app = file.procName ?? "The app"
        bundleIdentifier = file.bundleInfo?.CFBundleIdentifier ?? ""

        var lines: [String] = []
        if let exception = file.exception {
            lines.append("- Exception: " + [exception.type, exception.signal, exception.subtype].compactMap { $0 }.joined(separator: ", "))
        }
        if let end = file.termination {
            let words = [end.namespace, end.indicator].compactMap { $0 } + (end.reasons ?? [])
            if !words.isEmpty { lines.append("- Ended by: " + words.joined(separator: ", ")) }
        }
        // Swift's own message, such as "Index out of range", is here.
        for message in (file.asi ?? [:]).sorted(by: { $0.key < $1.key }).flatMap(\.value) { lines.append("- Message: \(message)") }
        lines.append("- \([file.osVersion?.train, file.captureTime, file.bundleInfo?.CFBundleShortVersionString.map { "app version " + $0 }].compactMap { $0 }.joined(separator: ", "))")

        func show(_ title: String, _ frames: [File.Frame]?) {
            guard let frames, !frames.isEmpty else { return }
            lines += ["", title, "", "````"]
            for (index, frame) in frames.prefix(40).enumerated() {
                let image = frame.imageIndex.flatMap { file.usedImages?.indices.contains($0) == true ? file.usedImages?[$0].name : nil } ?? "?"
                var place = frame.symbol.map { Self.readable($0) + (frame.symbolLocation.map { " + \($0)" } ?? "") } ?? "offset \(frame.imageOffset ?? 0)"
                if let source = frame.sourceFile { place += " (\(source):\(frame.sourceLine ?? 0))" }
                lines.append("\(index)  \(image)  \(place)")
            }
            lines.append("````")
        }
        show("Where the exception was thrown:", file.lastExceptionBacktrace)
        let threads = file.threads ?? []
        let crashed = file.faultingThread.flatMap { threads.indices.contains($0) ? threads[$0] : nil } ?? threads.first { $0.triggered == true }
        show("The thread that crashed:", crashed?.frames)
        self.lines = lines
    }

    /// Turns `$s4Test1fyyF` into `Test.f() -> ()`.
    static func readable(_ symbol: String) -> String {
        guard symbol.hasPrefix("$s") || symbol.hasPrefix("_$s"),
              let text = symbol.utf8CString.withUnsafeBufferPointer({ demangle($0.baseAddress, UInt($0.count - 1), nil, nil, 0) }) else { return symbol }
        defer { free(text) }
        return String(cString: text)
    }
}

@_silgen_name("swift_demangle")
private func demangle(_ name: UnsafePointer<CChar>?, _ length: UInt, _ output: UnsafeMutablePointer<CChar>?,
                      _ size: UnsafeMutablePointer<UInt>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?
