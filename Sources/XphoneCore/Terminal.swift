import Foundation

/// Things a terminal command needs from the app around it.
public protocol TerminalHost: AnyObject, Sendable {
    /// Builds the project at `folder` and returns the IPA. Messages go through `print`.
    func build(_ folder: URL, print: @escaping @Sendable (String) -> Void) async throws -> URL
    func clean() async throws
    /// Shows the share sheet, or whatever suits the system.
    func export(_ file: URL) async throws
    func open(_ url: URL) async throws
    /// Shows the last build's report, and sends it to GitHub if the person agrees. Returns whether it was sent.
    func sendReport(of project: URL) async throws -> Bool
    func gitHub(for folder: URL) async -> GitHubSync
}

/// A small command line for the projects folder. iOS can't start programs, so every command is built in.
public actor Terminal {
    public struct Failure: Error, LocalizedError, Equatable {
        let text: String
        public var errorDescription: String? { text }
    }

    private let scope: FileScope
    private weak var host: TerminalHost?
    /// Where the person is, relative to the projects folder.
    public private(set) var folder = ""
    private var fm: FileManager { .default }

    public init(root: URL, host: TerminalHost?) {
        scope = FileScope(root)
        self.host = host
    }

    public var prompt: String { "/" + folder }

    public func enter(_ folder: URL) { self.folder = scope.relative(folder) }

    /// Runs a line such as `cd App && grep -n Text *.swift | head`. Returns false if a command failed.
    @discardableResult
    public func run(_ line: String, print: @escaping @Sendable (String) -> Void) async -> Bool {
        do {
            for step in try Self.parse(line) {
                var input = ""
                for (index, command) in step.enumerated() {
                    try Task.checkCancellation()
                    let isLast = index == step.count - 1
                    let output = try await execute(command.words, input: input, print: print)
                    if let target = command.output {
                        let url = try scope.resolve(target.path, from: folder)
                        let old = target.append && fm.fileExists(atPath: url.path) ? try scope.text(of: url) : ""
                        try scope.write(old + output, to: url)
                        input = ""
                    } else if isLast {
                        if !output.isEmpty { print(output.hasSuffix("\n") ? String(output.dropLast()) : output) }
                    } else {
                        input = output
                    }
                }
            }
            return true
        } catch is CancellationError {
            print("Stopped.")
        } catch {
            print(error.localizedDescription)
        }
        return false
    }

    // MARK: Reading a line

    struct Word: Equatable { var text: String, hasPattern = false }
    struct Command: Equatable {
        var words: [Word] = []
        var output: Target?
        struct Target: Equatable { let path: String, append: Bool }
    }

    /// Steps (split by `&&` or `;`), each a row of commands joined with `|`.
    static func parse(_ line: String) throws -> [[Command]] {
        var steps: [[Command]] = [], step: [Command] = [], command = Command(), word: Word?
        var redirect: Bool?  // Waiting for a file name; true to append.
        let characters = Array(line)
        var index = 0

        func endWord() {
            guard let done = word else { return }
            if let append = redirect {
                command.output = .init(path: done.text, append: append)
                redirect = nil
            } else {
                command.words.append(done)
            }
            word = nil
        }
        func endCommand() throws {
            endWord()
            guard redirect == nil else { throw Failure(text: "A file name is missing after >.") }
            guard !command.words.isEmpty else { throw Failure(text: "A command is missing.") }
            step.append(command)
            command = Command()
        }
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            index += 1
            switch character {
            case "'", "\"":
                var text = word ?? Word(text: "")
                while index < characters.count, characters[index] != character {
                    if character == "\"", characters[index] == "\\", index + 1 < characters.count, "\"\\".contains(characters[index + 1]) {
                        index += 1
                    }
                    text.text.append(characters[index])
                    index += 1
                }
                guard index < characters.count else { throw Failure(text: "A closing \(character) is missing.") }
                index += 1
                word = text
            case "\\":
                if let next { word = Word(text: (word?.text ?? "") + String(next), hasPattern: word?.hasPattern ?? false); index += 1 }
            case "|":
                try endCommand()
            case ">":
                endWord()
                redirect = next == ">"
                if next == ">" { index += 1 }
            case "&", ";":
                if character == "&" {
                    guard next == "&" else { throw Failure(text: "Commands can't run in the background. Use && to run one after another.") }
                    index += 1
                }
                try endCommand()
                steps.append(step)
                step = []
            case "#" where word == nil: index = characters.count
            case _ where character.isWhitespace: endWord()
            default:
                var text = word ?? Word(text: "")
                text.text.append(character)
                if character == "*" || character == "?" { text.hasPattern = true }
                word = text
            }
        }
        endWord()
        if !command.words.isEmpty || !step.isEmpty || redirect != nil || command.output != nil { try endCommand() }
        if !step.isEmpty { steps.append(step) }
        return steps
    }

    /// Replaces `*.swift` with the files it matches.
    private func expand(_ words: [Word]) throws -> [String] {
        try words.flatMap { word -> [String] in
            guard word.hasPattern else { return [word.text] }
            let parts = word.text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            var found = [word.text.hasPrefix("/") ? "/" : ""]
            for part in parts {
                found = try found.flatMap { base -> [String] in
                    let path = { (name: String) in base.isEmpty || base == "/" ? base + name : base + "/" + name }
                    guard part.contains("*") || part.contains("?") else { return [path(part)] }
                    let url = try scope.resolve(base, from: folder)
                    guard scope.isFolder(url) else { return [] }
                    return try scope.children(of: url).map(\.lastPathComponent).filter { Glob.matches(part, $0) }.map(path)
                }
            }
            return found.isEmpty ? [word.text] : found
        }
    }

    // MARK: Commands

    public static let help = """
    Files     ls [-al], cd, pwd, cat, head, tail, wc, find, grep [-inr], tree
              mkdir, touch, cp [-r], mv, rm [-r], echo, sort, zip, unzip
              Join with |, &&, ;  Save output with > or >>
    Project   build, clean, export, open <file or link>
              app [name]    shows the project's apps, or chooses the one to build
    GitHub    git clone <owner/name>, git connect <owner/name>
              git status, git diff [file], git restore <file>, git log
              git pull [--mine|--theirs], git push "message"
              git push --new-branch <name> "message"
              Files that look like keys stay here unless you add --with-secrets
              git branch [name], git switch <name>, git merge <name>
    Claude    claude        opens Claude Code, which works on the GitHub copy
              sync          gets the newest code from GitHub, then builds it
              report        sends the last build's errors and log, for Claude to fix
    Other     clear, help

    iOS can't start other programs, so python, node and scripts don't work here.
    """

    private func execute(_ words: [Word], input: String, print: @escaping @Sendable (String) -> Void) async throws -> String {
        let name = words[0].text
        let words = Array(words.dropFirst())
        let expanded = name == "git" ? words.map(\.text) : try expand(words)
        let takesFlags = !["echo", "git", "find", "head", "tail"].contains(name)
        let flags = takesFlags ? Set(expanded.filter { $0.hasPrefix("-") && $0.count > 1 }.flatMap { $0.dropFirst() }) : []
        let arguments = takesFlags ? expanded.filter { !($0.hasPrefix("-") && $0.count > 1) } : expanded

        func url(_ path: String, mustExist: Bool = true) throws -> URL {
            let url = try scope.resolve(path, from: folder)
            if mustExist, !fm.fileExists(atPath: url.path) { throw FileScope.ScopeError.missing(path) }
            return url
        }
        func need(_ count: Int, _ usage: String) throws {
            guard arguments.count >= count else { throw Failure(text: "Usage: \(usage)") }
        }
        func texts(_ paths: [String]) throws -> [(name: String, text: String)] {
            paths.isEmpty ? [("", input)] : try paths.map { ($0, try scope.text(of: url($0))) }
        }
        func lines(_ text: String) -> [Substring] {
            var result = text.split(separator: "\n", omittingEmptySubsequences: false)
            if result.last == "" { result.removeLast() }
            return result
        }
        func joined<S: StringProtocol>(_ lines: some Sequence<S>) -> String { lines.map { $0 + "\n" }.joined() }

        switch name {
        case "help": return Self.help
        case "pwd": return prompt
        case "clear": print("\u{c}"); return ""
        case "echo": return arguments.joined(separator: " ") + "\n"
        case "ls":
            let hidden = flags.contains("a")
            func list(_ items: [URL], names: [String]? = nil) -> String {
                joined(items.enumerated().map { index, item -> String in
                    let label = (names?[index] ?? item.lastPathComponent) + (scope.isFolder(item) ? "/" : "")
                    guard flags.contains("l") else { return label }
                    let size = (try? fm.attributesOfItem(atPath: item.path)[.size] as? NSNumber)?.intValue ?? 0
                    return String(repeating: " ", count: max(0, 10 - "\(size)".count)) + "\(size)  \(label)"
                })
            }
            // Files first, then what is in each folder.
            let paths = arguments.isEmpty ? [""] : arguments
            let files = try paths.filter { !scope.isFolder(try url($0)) }, folders = paths.filter { !files.contains($0) }
            return ((files.isEmpty ? [] : [list(try files.map { try url($0) }, names: files)]) + (try folders.map { path in
                (paths.count > 1 ? "\(path):\n" : "") + list(try scope.children(of: url(path), hidden: hidden))
            })).joined(separator: "\n")
        case "cd":
            let target = try url(arguments.first ?? "/")
            guard scope.isFolder(target) else { throw Failure(text: "\(arguments.first ?? "") isn't a folder.") }
            folder = scope.relative(target)
            return ""
        case "cat": return try texts(arguments).map(\.text).joined()
        case "head", "tail":
            var count = 10, paths = arguments
            if let first = paths.first, first.hasPrefix("-") {
                paths.removeFirst()
                let number = first == "-n" ? (paths.isEmpty ? "" : paths.removeFirst()) : String(first.dropFirst(first.hasPrefix("-n") ? 2 : 1))
                guard let value = Int(number), value >= 0 else { throw Failure(text: "Usage: \(name) [-n number] file") }
                count = value
            }
            return try texts(paths).map { item in
                joined(name == "head" ? lines(item.text).prefix(count) : lines(item.text).suffix(count))
            }.joined()
        case "sort":
            let sorted = try texts(arguments).flatMap { lines($0.text) }.sorted()
            return joined(flags.contains("r") ? sorted.reversed() : sorted)
        case "wc":
            return joined(try texts(arguments).map { item in
                let words = item.text.split(whereSeparator: \.isWhitespace).count
                let counts = flags.contains("l") ? "\(lines(item.text).count)" : "\(lines(item.text).count) lines, \(words) words, \(item.text.utf8.count) bytes"
                return item.name.isEmpty ? counts : counts + "  " + item.name
            })
        case "grep":
            try need(1, "grep [-inr] text [files]")
            let options: String.CompareOptions = flags.contains("i") ? [.regularExpression, .caseInsensitive] : .regularExpression
            guard (try? NSRegularExpression(pattern: arguments[0])) != nil else { throw Failure(text: "That search pattern isn't valid.") }
            var sources: [(name: String, text: String)] = []
            if arguments.count == 1, !flags.contains("r") { sources = [("", input)] }
            for path in arguments.count == 1 && flags.contains("r") ? [""] : Array(arguments.dropFirst()) {
                let target = try url(path)
                if scope.isFolder(target) {
                    guard flags.contains("r") else { throw Failure(text: "\(path) is a folder. Add -r to search inside it.") }
                    let base = scope.relative(try url(""))
                    for file in try scope.files(in: target) {
                        guard let text = try? scope.text(of: file) else { continue }
                        let full = scope.relative(file)
                        sources.append((base.isEmpty || !full.hasPrefix(base + "/") ? full : String(full.dropFirst(base.count + 1)), text))
                    }
                } else {
                    sources.append((path, try scope.text(of: target)))
                }
            }
            let showsName = sources.count > 1 || flags.contains("r")
            return joined(sources.flatMap { item in
                lines(item.text).enumerated().filter { $0.element.range(of: arguments[0], options: options) != nil }.map {
                    (showsName ? item.name + ":" : "") + (flags.contains("n") ? "\($0.offset + 1):" : "") + $0.element
                }
            })
        case "find":
            var rest = arguments[...], pattern = "*", start = "."
            if let first = rest.first, !first.hasPrefix("-") { start = first; rest = rest.dropFirst() }
            if rest.first == "-name", rest.count == 2 { pattern = rest.last! }
            else if !rest.isEmpty { throw Failure(text: "Usage: find [folder] [-name \"*.swift\"]") }
            let target = try url(start), base = scope.relative(target)
            return joined(try scope.files(in: target).filter { Glob.matches(pattern, $0.lastPathComponent) }.map { file in
                let path = scope.relative(file)
                return start + "/" + (base.isEmpty ? path : String(path.dropFirst(base.count + 1)))
            })
        case "tree":
            func draw(_ folder: URL, _ indent: String) throws -> [String] {
                try scope.children(of: folder).flatMap { child -> [String] in
                    let isFolder = scope.isFolder(child) && (try? fm.destinationOfSymbolicLink(atPath: child.path)) == nil
                    return [indent + child.lastPathComponent + (isFolder ? "/" : "")] + (isFolder ? try draw(child, indent + "  ") : [])
                }
            }
            return joined(try draw(url(arguments.first ?? ""), ""))
        case "mkdir":
            try need(1, "mkdir folder")
            for path in arguments { try fm.createDirectory(at: url(path, mustExist: false), withIntermediateDirectories: true) }
            return ""
        case "touch":
            try need(1, "touch file")
            for path in arguments {
                let target = try url(path, mustExist: false)
                if !fm.fileExists(atPath: target.path) { try scope.write("", to: target) }
            }
            return ""
        case "rm":
            try need(1, "rm [-r] file")
            for path in arguments {
                let target = try scope.resolve(path, from: folder)
                if flags.contains("f"), !fm.fileExists(atPath: target.path) { continue }
                _ = try url(path)
                guard target.path != scope.root.path else { throw Failure(text: "The projects folder itself can't be deleted.") }
                guard !(prompt + "/").hasPrefix("/" + scope.relative(target) + "/") else { throw Failure(text: "You are inside \(path). Leave it first with cd.") }
                guard !scope.isFolder(target) || flags.contains("r") else { throw Failure(text: "\(path) is a folder. Use rm -r to delete it and everything in it.") }
                try fm.removeItem(at: target)
            }
            return ""
        case "cp", "mv":
            try need(2, "\(name) from to")
            let end = try url(arguments.last!, mustExist: false), intoFolder = scope.isFolder(end)
            guard arguments.count == 2 || intoFolder else { throw Failure(text: "\(arguments.last!) isn't a folder.") }
            for path in arguments.dropLast() {
                let source = try url(path)
                guard source.path != scope.root.path else { throw Failure(text: "The projects folder itself can't be moved.") }
                if name == "cp", scope.isFolder(source), !flags.contains("r") { throw Failure(text: "\(path) is a folder. Use cp -r.") }
                let target = intoFolder ? end.appendingPathComponent(source.lastPathComponent) : end
                guard target.path != source.path, !target.path.hasPrefix(source.path + "/") else { throw Failure(text: "\(path) can't go into itself.") }
                if fm.fileExists(atPath: target.path) {
                    guard !scope.isFolder(target), !scope.isFolder(source) else { throw FileScope.ScopeError.exists(scope.relative(target)) }
                    try fm.removeItem(at: target)
                }
                if name == "cp" { try fm.copyItem(at: source, to: target) } else { try fm.moveItem(at: source, to: target) }
            }
            return ""
        case "zip":
            try need(2, "zip archive.zip folder")
            let source = try url(arguments[1]), target = try url(arguments[0], mustExist: false)
            guard scope.isFolder(source), !target.path.hasPrefix(source.path + "/") else { throw Failure(text: "Usage: zip archive.zip folder") }
            try Zip.pack(folder: source, as: source.lastPathComponent, executables: [], to: target)
            return ""
        case "unzip":
            try need(1, "unzip archive.zip [folder]")
            let archive = try url(arguments[0])
            let target = try url(arguments.count > 1 ? arguments[1] : archive.deletingPathExtension().lastPathComponent, mustExist: false)
            guard !fm.fileExists(atPath: target.path) else { throw FileScope.ScopeError.exists(scope.relative(target)) }
            try Project.forgetNotes(in: try Unzip.unpack(archive, to: target))
            try Project.forgetNotes(in: target)
            return "Unpacked into \(scope.relative(target))\n"
        case "build", "export":
            let ipa = try await needHost().build(project(), print: print)
            if name == "export" { try await needHost().export(ipa) }
            return "Built \(ipa.lastPathComponent)\n"
        case "clean":
            try await needHost().clean()
            return ""
        case "open":
            try need(1, "open file-or-link")
            if arguments[0].hasPrefix("https://"), let link = URL(string: arguments[0]) { try await needHost().open(link) }
            else { try await needHost().open(url(arguments[0])) }
            return ""
        case "claude":
            try await needHost().open(URL(string: "https://claude.ai/code")!)
            return "Claude Code can't run on iPhone, so it works on the project's GitHub copy. Type sync to get its changes.\n"
        case "sync":
            print(try await git(["pull"]))
            return try await execute([Word(text: "build")], input: "", print: print)
        case "report":
            return try await needHost().sendReport(of: project()) ? "Sent.\n" : "Not sent.\n"
        case "app":
            let place = try project(), apps = try Project.apps(in: place)
            if let name = arguments.first {
                guard let app = apps.first(where: { $0.name == name }) else { throw Failure(text: "This project has no iPhone app called \(name).") }
                try Project.choose(app, in: place)
            }
            let chosen = try Project.chosenApp(in: place)
            return apps.isEmpty ? "This project has no Xcode project file.\n"
                : apps.map { ($0 == chosen ? "* " : "  ") + $0.name + "  (\($0.file))\n" }.joined()
        case "git": return try await git(arguments)
        case "python", "python3", "node", "npm", "sh", "bash", "xcodebuild", "swift", "ssh", "brew":
            throw Failure(text: "\(name) can't run here, because iOS can't start other programs. Type help for the commands.")
        default: throw Failure(text: "\(name): unknown command. Type help for the list.")
        }
    }

    private func needHost() throws -> TerminalHost {
        guard let host else { throw Failure(text: "This isn't available here.") }
        return host
    }

    /// The project the person is in: the first folder below the projects folder.
    private func project() throws -> URL {
        guard let name = folder.split(separator: "/").first else { throw Failure(text: "Go into a project first, for example: cd MyApp") }
        return scope.root.appendingPathComponent(String(name))
    }

    /// A path as GitHub knows it, from the top of the project.
    private func projectPath(_ path: String) throws -> String {
        FileScope(try project()).relative(try scope.resolve(path, from: folder))
    }

    private func git(_ arguments: [String]) async throws -> String {
        func list(_ changes: GitHubSync.Changes) -> String {
            (changes.added.map { "new      " + $0 } + changes.changed.map { "changed  " + $0 } + changes.deleted.map { "deleted  " + $0 })
                .map { $0 + "\n" }.joined()
        }
        func notes(_ changes: GitHubSync.Changes) -> String { changes.notes.map { $0 + "\n" }.joined() }
        let action = arguments.first ?? "", value = arguments.dropFirst().first { !$0.hasPrefix("-") }
        if action == "clone" {
            guard let value else { throw Failure(text: "Usage: git clone owner/name") }
            let name = try GitHubSync.parse(value).1, target = try scope.resolve(name, from: "")
            guard !fm.fileExists(atPath: target.path) else { throw FileScope.ScopeError.exists(name) }
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            do {
                let sync = try await needHost().gitHub(for: target)
                try await sync.connect(to: value)
                let new = try await sync.pull()
                folder = name
                return "Copied \(new.added.count) files into \(name)\n" + notes(new)
            } catch {
                try? fm.removeItem(at: target)
                throw error
            }
        }
        let sync = try await needHost().gitHub(for: project())
        switch action {
        case "connect":
            guard let value else { throw Failure(text: "Usage: git connect owner/name") }
            try await sync.connect(to: value)
            return "Connected. Run git pull, then git push.\n"
        case "status":
            let changes = try sync.status()
            return "\(sync.repository ?? ""), branch \(sync.branch ?? "")\n" + (changes.isEmpty ? "No changes.\n" : list(changes))
        case "pull":
            let changes = try await sync.pull(arguments.contains("--mine") ? .mine : arguments.contains("--theirs") ? .theirs : .ask)
            return changes.isEmpty ? "Already up to date.\n" : list(changes) + notes(changes)
        case "diff":
            let changes = try sync.status(), all = changes.added + changes.changed + changes.deleted
            let start = try value.map(projectPath)
            let chosen = all.filter { path in start.map { $0.isEmpty || path == $0 || path.hasPrefix($0 + "/") } ?? true }
            var text = ""
            for path in chosen.sorted() {
                text += "--- \(path)\n" + (try await sync.changedLines(path)?.text ?? "This file isn't text.\n")
            }
            return text.isEmpty ? "No changes.\n" : text
        case "log":
            let synced = sync.syncedVersion
            return try await sync.history(limit: 20).map { version in
                "\(version.id == synced ? "* " : "  ")\(version.id.prefix(7)) \(version.date.map { $0.formatted(.iso8601.year().month().day()) } ?? "") \(version.title) (\(version.author))\n"
            }.joined()
        case "restore":
            guard let value else { throw Failure(text: "Usage: git restore file") }
            let path = try projectPath(value)
            try await sync.restore(path)
            return "\(path) is as it was at the last pull or push.\n"
        case "push", "commit":
            var words = arguments.dropFirst().filter { !["-m", "--with-secrets"].contains($0) }
            let secrets = arguments.contains("--with-secrets") ? [] : try sync.status().secrets, left = Set(secrets)
            let warning = secrets.isEmpty ? "" : "Not sent, because they look like keys or passwords: \(secrets.joined(separator: ", ")). Add them to .gitignore, or use --with-secrets.\n"
            if words.first == "--new-branch", words.count > 2 {
                let name = words[1]
                words.removeFirst(2)
                return list(try await sync.push(message: words.joined(separator: " "), toNewBranch: name, leavingOut: left)) + "Pushed to the new branch \(name).\n" + warning
            }
            guard !words.isEmpty else { throw Failure(text: "Usage: git push \"what changed\"") }
            guard !secrets.isEmpty else { return list(try await sync.push(message: words.joined(separator: " "))) + "Pushed.\n" }
            do { return list(try await sync.push(message: words.joined(separator: " "), leavingOut: left)) + "Pushed.\n" + warning } catch GitHubSync.SyncError.nothingToPush {
                throw Failure(text: "Nothing else to push. " + warning.trimmingCharacters(in: .newlines))
            }
        case "branch":
            if let value {
                try await sync.createBranch(value)
                return "Now on the new branch \(value).\n"
            }
            return try await sync.branches().map { ($0 == sync.branch ? "* " : "  ") + $0 + "\n" }.joined()
        case "switch", "checkout":
            guard let value else { throw Failure(text: "Usage: git switch branch") }
            try await sync.switchBranch(to: value)
            return "Now on \(value).\n"
        case "merge":
            guard let value else { throw Failure(text: "Usage: git merge branch") }
            let changes = try await sync.merge(value)
            return changes.isEmpty ? "Nothing to merge.\n" : list(changes) + notes(changes)
        default: throw Failure(text: "git knows: clone, connect, status, diff, restore, log, pull, push, branch, switch, merge.")
        }
    }
}
