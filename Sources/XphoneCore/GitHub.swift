import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public typealias HTTP = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Keeps a project folder in step with a GitHub repository, through GitHub's web service.
/// The `git` program can't run on iPhone, so there is no local history: only the last synced commit is remembered.
public struct GitHubSync: Sendable {
    public enum SyncError: Error, LocalizedError, Equatable {
        case badName, notConnected, unchanged(String), nothingToPush, pullFirst, unpushed, tooLarge
        case damaged(String), mergeConflict(String)
        case conflicts([String]), service(Int, String), changedAgain
        case editedMeanwhile(String), inTheWay(String), noCommonStart
        public var errorDescription: String? {
            switch self {
            case .badName: return "Write the repository as owner/name."
            case .notConnected: return "This project isn't connected to GitHub."
            case .editedMeanwhile(let path): return "\(path) changed here while the code was on its way, so nothing was replaced. Try again."
            case .inTheWay(let path): return "\(path) on this iPhone is in the way of GitHub's version, so nothing was changed. Move or rename it, then try again."
            case .noCommonStart: return "The project's note about GitHub can't be read. Connect it to GitHub again."
            case .changedAgain: return "The file changed in the meantime. Look at its changes again."
            case .unchanged(let path): return "\(path) has no changes."
            case .nothingToPush: return "There are no changes to push."
            case .pullFirst: return "GitHub has newer changes. Pull first."
            case .unpushed: return "There are changes that aren't on GitHub yet. Push them first."
            case .mergeConflict(let branch):
                return "\(branch) and this branch changed the same lines. Merge them on github.com, then pull."
            case .tooLarge: return "This repository has too many files to sync."
            case .damaged(let path): return "\(path) didn't arrive correctly, so nothing was changed. Try again."
            case .conflicts(let paths):
                return "Changed both here and on GitHub, so nothing was pulled:\n" + paths.joined(separator: "\n")
                    + "\nPull with --mine to keep yours, or --theirs to take GitHub's."
            case .service(401, _): return "GitHub didn't accept the access token. It may have expired or been deleted. Make a new one in Settings."
            case .service(403, let text), .service(429, let text): return "GitHub refused: \(text)"
            case .service(404, _): return "GitHub can't find that. Check the name, and that your token can open it."
            case .service(let code, let text): return "GitHub answered with error \(code): \(text)"
            }
        }
    }

    public enum Preference: Sendable { case ask, mine, theirs }

    public struct Changes: Equatable, Sendable {
        public var added: [String] = [], changed: [String] = [], deleted: [String] = []
        /// What the person should know about files that couldn't come along.
        public var notes: [String] = []
        public init(added: [String] = [], changed: [String] = [], deleted: [String] = []) {
            (self.added, self.changed, self.deleted) = (added, changed, deleted)
        }
        public var isEmpty: Bool { added.isEmpty && changed.isEmpty && deleted.isEmpty }
        public var paths: [String] { added + changed + deleted }
        /// New or edited files that usually hold keys or passwords.
        public var secrets: [String] { (added + changed).filter(GitHubSync.looksSecret) }
    }

    struct Entry: Codable, Equatable { var sha: String, mode: String }
    struct State: Codable, Equatable {
        var owner: String, repo: String, branch: String
        /// The last synced commit. Empty before the first pull.
        var commit = ""
        var files: [String: Entry] = [:]
        var git: String { "repos/\(owner)/\(repo)/git" }
    }

    let folder: URL
    let token: String?
    let http: HTTP

    public init(folder: URL, token: String?, http: @escaping HTTP) {
        self.folder = folder.standardizedFileURL.resolvingSymlinksInPath()
        self.token = token
        self.http = http
    }

    private var stateFile: URL { folder.appendingPathComponent(".xphone/github.json") }

    func state() throws -> State {
        guard let data = try? Data(contentsOf: stateFile) else { throw SyncError.notConnected }
        guard let state = try? JSONDecoder().decode(State.self, from: data), let (owner, repo) = try? Self.parse("\(state.owner)/\(state.repo)"),
              (owner, repo) == (state.owner, state.repo), state.commit.allSatisfy(\.isHexDigit) else { throw SyncError.noCommonStart }
        return state
    }

    private func save(_ state: State) throws {
        try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    /// `owner/name`, for showing.
    public var repository: String? { (try? state()).map { "\($0.owner)/\($0.repo)" } }

    // MARK: Actions

    /// Remembers the repository. Nothing is copied until the first pull.
    public func connect(to name: String) async throws {
        let (owner, repo) = try Self.parse(name)
        struct Repository: Decodable { let default_branch: String }
        let info: Repository = try await get("repos/\(owner)/\(repo)")
        try save(State(owner: owner, repo: repo, branch: info.default_branch))
    }

    /// The repositories the token can open, newest changes first.
    public func repositories() async throws -> [String] {
        struct Repository: Decodable { let full_name: String }
        let list: [Repository] = try await get("user/repos?sort=pushed&per_page=100")
        return list.map(\.full_name)
    }

    /// GitHub's page for making a token, filled in with the rights Xphone needs. The person still picks the repositories.
    public static let tokenPage = URL(string: "https://github.com/settings/personal-access-tokens/new?name=Xphone"
        + "&description=Lets+Xphone+get+and+send+code&expires_in=90&contents=write&pull_requests=write")!

    static func parse(_ name: String) throws -> (String, String) {
        var text = name.trimmingCharacters(in: .whitespaces)
        for prefix in ["https://github.com/", "http://github.com/", "github.com/"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let isSafe = parts.allSatisfy { part in
            !part.isEmpty && !part.hasPrefix(".") && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        }
        guard parts.count == 2, isSafe else { throw SyncError.badName }
        return (parts[0], parts[1])
    }

    // MARK: Seeing and undoing changes

    /// A file as it was at the last sync, or nil if it wasn't there.
    func original(_ path: String) async throws -> Data? {
        let state = try state()
        guard let entry = state.files[path] else { return nil }
        var result: Data?
        try await download([(path, entry.sha)], state) { result = $2 }
        return result
    }

    /// The lines of a file that changed here since the last sync. Nil if the file isn't text.
    public func changedLines(_ path: String) async throws -> TextDiff? {
        let url = try FileScope(folder).resolve(path)
        let old = try await original(path) ?? Data()
        let new = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : Data()
        func text(_ data: Data) -> String? { data.prefix(8192).contains(0) ? nil : String(data: data, encoding: .utf8) }
        guard let before = text(old), let after = text(new) else { return nil }
        return TextDiff(from: before, to: after)
    }

    /// Takes back one change inside a file. `shown` is the comparison the person looked at.
    public func undo(_ change: [TextDiff.Line], in path: String, shown: TextDiff) async throws {
        let url = try FileScope(folder).resolve(path)
        let old = String(decoding: try await original(path) ?? Data(), as: UTF8.self)
        guard let new = String(data: try Data(contentsOf: url), encoding: .utf8), !change.isEmpty, TextDiff(from: old, to: new) == shown else { throw SyncError.changedAgain }
        try Data(TextDiff.undoing(change, from: old, to: new).utf8).write(to: url, options: .atomic)
    }

    /// Puts one file back as it was at the last sync. A file that is new here is deleted.
    public func restore(_ path: String) async throws {
        let changes = try status(), url = try FileScope(folder).resolve(path), fm = FileManager.default
        guard (changes.added + changes.changed + changes.deleted).contains(path) else { throw SyncError.unchanged(path) }
        // The Xcode project file lists the files, so it must follow. If it can't be changed, the file still goes back.
        var editor = path.hasSuffix(".pbxproj") ? nil : try? ProjectEditor(folder)
        guard let data = try await original(path) else {
            try fm.removeItem(at: url)
            try? editor?.remove(url)
            return
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        if changes.deleted.contains(path), let list = editor?.path(in: folder),
           let before = try? await original(list), String(decoding: before, as: UTF8.self).contains(url.lastPathComponent) {
            try? editor?.add(url)
        }
    }

    /// What changed here since the last sync.
    public func status() throws -> Changes {
        try Self.steps.withLock(recover)
        let state = try state()
        return Self.changes(from: state.files, to: try localFiles(tracked: state.files))
    }

    private static func changes(from base: [String: Entry], to local: [String: String]) -> Changes {
        var result = Changes()
        for (path, sha) in local {
            if let old = base[path] { if old.sha != sha { result.changed.append(path) } } else { result.added.append(path) }
        }
        result.deleted = base.keys.filter { local[$0] == nil }
        result.added.sort(); result.changed.sort(); result.deleted.sort()
        return result
    }

    /// Brings in GitHub's changes. If a file changed on both sides and no side is preferred, nothing is touched.
    @discardableResult
    public func pull(_ preference: Preference = .ask) async throws -> Changes {
        let state = try state()
        return try await pull(preference, from: state, to: state)
    }

    /// `state` is what this copy matches now. `new` can name another branch. Either all files change, or none.
    private func pull(_ preference: Preference, from state: State, to new: State) async throws -> Changes {
        try Self.steps.withLock(recover)
        var new = new
        let head = try await head(new)
        guard head != state.commit else {
            if new != state { try save(new) }
            return Changes()
        }
        let (remote, leftOut) = try await tree(new, commit: head)
        let local = try localFiles(tracked: state.files.merging(remote) { $1 })

        var result = Changes(), conflicts: [String] = [], wanted: [(String, String)] = []
        for path in Set(remote.keys).union(state.files.keys) {
            let theirs = remote[path]?.sha, mine = local[path], base = state.files[path]?.sha
            if theirs == mine || theirs == base { continue }
            if mine != base {
                if preference == .ask { conflicts.append(path); continue }
                if preference == .mine { continue }
            }
            if let theirs {
                wanted.append((path, theirs))
                if mine == nil { result.added.append(path) } else { result.changed.append(path) }
            } else {
                result.deleted.append(path)
            }
        }
        guard conflicts.isEmpty else { throw SyncError.conflicts(conflicts.sorted()) }

        // Everything is downloaded and checked before the first file changes.
        let scope = FileScope(folder), fm = FileManager.default
        for path in result.paths { _ = try scope.resolve(path) }
        let incoming = fm.temporaryDirectory.appendingPathComponent("xphone-get-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: incoming) }
        try await download(wanted, commit: head, new, to: incoming)
        try Task.checkCancellation()
        let pointers = wanted.filter { Self.isPointer(incoming.appendingPathComponent($0.1)) }.map(\.0).sorted()
        if !pointers.isEmpty { result.notes.append("These files are kept in Git LFS, which Xphone can't get, so only a short note came in their place: " + Self.short(pointers)) }
        if !leftOut.isEmpty, state.commit.isEmpty { result.notes.append("Links and submodules stay on GitHub only: " + Self.short(leftOut)) }

        (new.commit, new.files) = (head, remote)
        try replace(wanted, deleted: result.deleted, seen: local, from: incoming, old: state, new: new)
        result.added.sort(); result.changed.sort(); result.deleted.sort()
        return result
    }

    private static func short(_ paths: [String]) -> String {
        paths.prefix(5).joined(separator: ", ") + (paths.count > 5 ? " and \(paths.count - 5) more" : "")
    }

    /// Whether a file is only the note that Git LFS leaves in the place of a large file.
    static func isPointer(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 42)) == Data("version https://git-lfs.github.com/spec/v1".utf8)
    }

    // MARK: Changing many files as one step

    /// Only one project at a time changes its files.
    private static let steps = NSLock()

    /// What is about to change, kept on disk so that it can be taken back, even after iOS ended the app halfway.
    private struct Plan: Codable { let new: State, incoming: [String], replaced: [String] }
    private var planFolder: URL { folder.appendingPathComponent(".xphone/step") }
    private var planFile: URL { planFolder.appendingPathComponent("plan.json") }
    private var keptFiles: URL { planFolder.appendingPathComponent("old") }

    private func replace(_ files: [(String, String)], deleted: [String], seen: [String: String], from incoming: URL, old: State, new: State) throws {
        Self.steps.lock()
        defer { Self.steps.unlock() }
        let scope = FileScope(folder), fm = FileManager.default
        // The download took a while. Nothing that was edited since then may be lost.
        guard try state() == old else { throw SyncError.changedAgain }
        for path in files.map(\.0) + deleted {
            let url = try scope.resolve(path), kind = try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            if let sha = seen[path] {
                guard kind == .typeRegular, try Self.blobName(Data(contentsOf: url)) == sha else { throw SyncError.editedMeanwhile(path) }
            } else if kind != nil, kind != .typeDirectory { throw SyncError.inTheWay(path) }
        }
        let replaced = files.map(\.0).filter { seen[$0] != nil } + deleted.filter { seen[$0] != nil }
        try? fm.removeItem(at: planFolder)
        try fm.createDirectory(at: keptFiles, withIntermediateDirectories: true)
        try JSONEncoder().encode(Plan(new: new, incoming: files.map(\.0), replaced: replaced)).write(to: planFile, options: .atomic)
        do {
            // Old files go first, because a folder can take the place of a file.
            for path in replaced { try move(try scope.resolve(path), to: keptFiles.appendingPathComponent(path)) }
            for path in deleted { removeEmptyFolders(above: path) }
            for (path, sha) in files {
                let url = try scope.resolve(path)
                var isFolder: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
                    guard try fm.contentsOfDirectory(atPath: url.path).isEmpty else { throw SyncError.inTheWay(path) }
                    try fm.removeItem(at: url)
                }
                do { try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) } catch {
                    var parent = url.deletingLastPathComponent()
                    while parent.path.count > scope.root.path.count {
                        if fm.fileExists(atPath: parent.path, isDirectory: &isFolder), !isFolder.boolValue { throw SyncError.inTheWay(scope.relative(parent)) }
                        parent.deleteLastPathComponent()
                    }
                    throw error
                }
                try fm.copyItem(at: incoming.appendingPathComponent(sha), to: url)
            }
            try save(new)
        } catch {
            try recover()
            throw error
        }
        try? fm.removeItem(at: planFolder)
    }

    private func move(_ from: URL, to target: URL) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: from, to: target)
    }

    /// Git doesn't know folders, so one that lost its last file goes too.
    private func removeEmptyFolders(above path: String) {
        var parts = path.split(separator: "/").dropLast()
        while !parts.isEmpty {
            let url = folder.appendingPathComponent(parts.joined(separator: "/"))
            guard (try? FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty) == true, (try? FileManager.default.removeItem(at: url)) != nil else { return }
            parts.removeLast()
        }
    }

    /// Takes back a step that stopped halfway. The lock must be held.
    private func recover() throws {
        let fm = FileManager.default, scope = FileScope(folder)
        guard let plan = (try? Data(contentsOf: planFile)).flatMap({ try? JSONDecoder().decode(Plan.self, from: $0) }) else { return }
        // If the new state was saved, only the clean-up is missing.
        if (try? state()) != plan.new {
            let kept = Set(plan.replaced.filter { fm.fileExists(atPath: keptFiles.appendingPathComponent($0).path) }), replaced = Set(plan.replaced)
            for path in plan.incoming where kept.contains(path) || !replaced.contains(path) {
                let url = try scope.resolve(path)
                guard !scope.isFolder(url) else { continue }
                try? fm.removeItem(at: url)
                removeEmptyFolders(above: path)
            }
            for path in kept.sorted() { try move(keptFiles.appendingPathComponent(path), to: try scope.resolve(path)) }
        }
        try fm.removeItem(at: planFolder)
    }

    // MARK: Sending

    /// Files that usually hold keys or passwords, which shouldn't end up in a repository by accident.
    public static func looksSecret(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased(), kind = (name as NSString).pathExtension
        if [".env.example", ".env.sample", ".env.template"].contains(name) { return false }
        return name == ".env" || name.hasPrefix(".env.") || [".netrc", ".npmrc", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"].contains(name)
            || ["p12", "pfx", "p8", "pem", "key", "keychain", "mobileprovision", "provisionprofile", "cer", "jks", "keystore"].contains(kind)
            || (["json", "plist", "swift", "txt", "xcconfig", "yml", "yaml"].contains(kind)
                && ["secret", "credential", "apikey", "api_key", "api-key", "password", "serviceaccount", "service-account"].contains { name.contains($0) })
    }

    /// Sends the changes to GitHub as one commit, but for the files in `leavingOut`, which stay changes. Never replaces work that is only on GitHub.
    @discardableResult
    public func push(message: String, leavingOut: Set<String> = []) async throws -> Changes {
        try Self.steps.withLock(recover)
        var state = try state()
        guard !state.commit.isEmpty, try await head(state) == state.commit else { throw SyncError.pullFirst }
        let changes = try await commit(message, &state, leavingOut)
        let _: Nothing = try await send("PATCH", state.git + "/refs/heads/" + Self.escape(state.branch),
                                        ["sha": state.commit, "force": false])
        try save(state)
        return changes
    }

    /// Sends the changes as a new branch that starts where this copy last matched GitHub. This works even when GitHub
    /// has moved on, so work from both sides is kept and can be merged there.
    @discardableResult
    public func push(message: String, toNewBranch name: String, leavingOut: Set<String> = []) async throws -> Changes {
        try Self.steps.withLock(recover)
        var state = try state()
        guard !state.commit.isEmpty else { throw SyncError.pullFirst }
        let changes = try await commit(message, &state, leavingOut)
        let _: Nothing = try await send("POST", state.git + "/refs", ["ref": "refs/heads/" + name, "sha": state.commit])
        state.branch = name
        try save(state)
        return changes
    }

    private struct Created: Decodable { let sha: String }

    /// Uploads the changes as a commit after `state.commit`, without moving any branch to it.
    private func commit(_ message: String, _ state: inout State, _ leavingOut: Set<String>) async throws -> Changes {
        var changes = Self.changes(from: state.files, to: try localFiles(tracked: state.files))
        changes.added.removeAll(where: leavingOut.contains)
        changes.changed.removeAll(where: leavingOut.contains)
        changes.deleted.removeAll(where: leavingOut.contains)
        guard !changes.isEmpty else { throw SyncError.nothingToPush }
        var files: [String: Source] = [:]
        for path in changes.deleted { files[path] = .deleted }
        for path in changes.added + changes.changed { files[path] = .file(folder.appendingPathComponent(path)) }
        let (sha, blobs) = try await commit(message, files, after: state.commit, modes: state.files.mapValues(\.mode), state)
        state.commit = sha
        changes.deleted.forEach { state.files[$0] = nil }
        for (path, blob) in blobs { state.files[path] = blob }
        return changes
    }

    /// Where the new contents of a file are. Files are read one at a time, because together they may not fit in memory.
    private enum Source {
        case deleted, data(Data), file(URL)
        func read() throws -> Data? {
            switch self {
            case .deleted: return nil
            case .data(let data): return data
            case .file(let url): return try Data(contentsOf: url)
            }
        }
    }

    private func commit(
        _ message: String, _ files: [String: Source], after parent: String?, modes: [String: String] = [:], _ state: State, textsInside: Bool = true
    ) async throws -> (String, [String: Entry]) {
        struct Commit: Decodable { let tree: Created }
        var blobs: [String: Entry] = [:], entries: [[String: Any]] = [], size = 0, uploads = 0
        var base: String?
        if let parent {
            let old: Commit = try await get(state.git + "/commits/\(parent)")
            base = old.tree.sha
        }
        func addTree() async throws {
            var body: [String: Any] = ["tree": entries]
            if let base { body["base_tree"] = base }
            let tree: Created = try await send("POST", state.git + "/trees", body)
            (base, entries, size) = (tree.sha, [], 0)
        }
        let gone = files.filter { if case .deleted = $0.value { return true } else { return false } }.keys.sorted()
        entries = gone.map { ["path": $0, "mode": modes[$0] ?? "100644", "type": "blob", "sha": NSNull()] }
        // GitHub can't put a file where the same request still removes a folder, or the other way round.
        let new = files.keys.filter { !gone.contains($0) }.sorted()
        if new.contains(where: { path in gone.contains { path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") } }) { try await addTree() }
        for path in new {
            try Task.checkCancellation()
            guard let data = try files[path]?.read() else { continue }
            var entry: [String: Any] = ["path": path, "mode": modes[path] ?? "100644", "type": "blob"]
            let sha = Self.blobName(data)
            // Texts travel inside the list of files. That saves a request for each, and GitHub allows only so many.
            if textsInside, data.count < 200_000, !data.contains(0), let text = String(data: data, encoding: .utf8), Data(text.utf8) == data {
                entry["content"] = text
                size += data.count
            } else {
                // GitHub allows about 80 new things a minute.
                uploads += 1
                if uploads > 60 { try await Task.sleep(nanoseconds: 800_000_000) }
                let blob: Created = try await send("POST", state.git + "/blobs", ["content": data.base64EncodedString(), "encoding": "base64"])
                guard blob.sha == sha else { throw SyncError.damaged(path) }
                entry["sha"] = sha
            }
            blobs[path] = Entry(sha: sha, mode: modes[path] ?? "100644")
            entries.append(entry)
            if size > 2_000_000 || entries.count >= 1000 { try await addTree() }
        }
        if !entries.isEmpty { try await addTree() }
        // GitHub must have understood every text as it is here.
        let result: Listing = try await get(state.git + "/trees/\(base ?? "")?recursive=1")
        let there = Dictionary(result.tree.map { ($0.path, $0.sha) }) { $1 }
        if let wrong = blobs.first(where: { there[$0.key] != $0.value.sha }), !result.truncated {
            guard textsInside else { throw SyncError.damaged(wrong.key) }
            return try await commit(message, files, after: parent, modes: modes, state, textsInside: false)
        }
        let commit: Created = try await send("POST", state.git + "/commits",
                                             ["message": message, "tree": base ?? "", "parents": parent.map { [$0] } ?? []])
        return (commit.sha, blobs)
    }

    /// Whether GitHub has something new for this branch.
    public func hasNews() async throws -> Bool {
        let state = try state()
        return try await head(state) != state.commit
    }

    public struct Branch: Equatable, Sendable, Identifiable {
        public let name: String, changed: Date?
        public var id: String { name }
    }

    /// The branches with the newest changes first, because Claude Code works on branches of its own.
    public func recentBranches(limit: Int = 30) async throws -> [Branch] {
        struct Commit: Decodable { struct Inner: Decodable { struct Person: Decodable { let date: String? }; let committer: Person? }; let commit: Inner }
        let state = try state(), names = try await branches()
        // Asking for every date is slow, so with many branches Claude's own ones go first.
        let chosen = Array((names.filter { $0.hasPrefix("claude/") } + names.filter { !$0.hasPrefix("claude/") }).prefix(limit))
        let dated = try await withThrowingTaskGroup(of: Branch.self) { group in
            for name in chosen {
                group.addTask {
                    let commit: Commit = try await get("repos/\(state.owner)/\(state.repo)/commits/" + Self.escape(name))
                    return Branch(name: name, changed: commit.commit.committer?.date.flatMap { ISO8601DateFormatter().date(from: $0) })
                }
            }
            return try await group.reduce(into: [Branch]()) { $0.append($1) }
        }
        return dated.sorted { ($0.changed ?? .distantPast, $1.name) > ($1.changed ?? .distantPast, $0.name) }
            + names.filter { !chosen.contains($0) }.map { Branch(name: $0, changed: nil) }
    }

    // MARK: History

    public struct Version: Equatable, Sendable, Identifiable {
        /// The commit's name.
        public let id: String, message: String, author: String, date: Date?
        public var title: String { message.split(whereSeparator: \.isNewline).first.map(String.init) ?? "" }
    }
    public struct FileChange: Equatable, Sendable, Identifiable {
        public let path: String, status: String
        /// The changed lines, in git's form. Nil for pictures and very large changes.
        public let patch: String?
        public var id: String { path }
    }

    /// The newest commits of this branch on GitHub.
    public func history(limit: Int = 50) async throws -> [Version] {
        struct Commit: Decodable {
            struct Inner: Decodable { struct Person: Decodable { let name: String?, date: String? }; let message: String, author: Person? }
            let sha: String, commit: Inner
        }
        let state = try state(), branch = state.branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? state.branch
        let list: [Commit] = try await get("repos/\(state.owner)/\(state.repo)/commits?per_page=\(limit)&sha=\(branch)")
        return list.map { item in
            Version(id: item.sha, message: item.commit.message, author: item.commit.author?.name ?? "",
                    date: item.commit.author?.date.flatMap { ISO8601DateFormatter().date(from: $0) })
        }
    }

    /// The files one commit changed.
    public func files(of version: String) async throws -> [FileChange] {
        struct Commit: Decodable { struct File: Decodable { let filename: String, status: String, patch: String? }; let files: [File]? }
        let state = try state()
        let commit: Commit = try await get("repos/\(state.owner)/\(state.repo)/commits/\(version)")
        return (commit.files ?? []).map { FileChange(path: $0.filename, status: $0.status, patch: $0.patch) }
    }

    /// The commit this copy last matched.
    public var syncedVersion: String? { (try? state().commit).flatMap { $0.isEmpty ? nil : $0 } }

    /// Whether anyone can read the repository.
    public func isPublic() async throws -> Bool {
        struct Repository: Decodable { let `private`: Bool }
        let state = try state()
        let info: Repository = try await get("repos/\(state.owner)/\(state.repo)")
        return !info.private
    }

    // MARK: Reports

    /// Reports have a branch of their own, so they never mix with the project's code.
    public static let reportBranch = "xphone-reports"

    public struct SentReport: Sendable, Equatable {
        public let page: URL
        /// The pull request that got the report too, if the branch has an open one.
        public var pullRequest: Int?
        /// Why the pull request didn't get it.
        public var problem: String?
    }

    /// Puts a report on the report branch, and on the branch's open pull request, where Claude Code can notice it.
    public func send(_ report: Report) async throws -> SentReport {
        let state = try state()
        var reports = state
        reports.branch = Self.reportBranch
        let parent: String?
        do { parent = try await head(reports) } catch SyncError.service(404, _), SyncError.service(409, _) { parent = nil }
        let folder = state.branch.replacingOccurrences(of: "/", with: "-")
        let (commit, _) = try await commit("Report from Xphone for \(state.branch)", [
            folder + "/report.md": .data(Data(report.text.utf8)), folder + "/log.txt": .data(Data(report.log.utf8)),
        ], after: parent, state)
        if parent == nil {
            let _: Nothing = try await send("POST", state.git + "/refs", ["ref": "refs/heads/" + Self.reportBranch, "sha": commit])
        } else {
            let _: Nothing = try await send("PATCH", state.git + "/refs/heads/" + Self.reportBranch, ["sha": commit, "force": false])
        }

        let page = "https://github.com/\(state.owner)/\(state.repo)/blob/\(commit)/\(Self.escape(folder))/"
        var sent = SentReport(page: URL(string: page + "report.md")!)
        do {
            struct PullRequest: Decodable { let number: Int }
            let query = "\(state.owner):\(state.branch)".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let open: [PullRequest] = try await get("repos/\(state.owner)/\(state.repo)/pulls?state=open&head=\(query)")
            if let number = open.first?.number {
                // A review, because that is what Claude Code says it reacts to on a pull request it watches.
                let text = String(report.text.prefix(60_000)) + "\n[Full log](\(page)log.txt)\n"
                let _: Nothing = try await send("POST", "repos/\(state.owner)/\(state.repo)/pulls/\(number)/reviews",
                                                ["event": "COMMENT", "body": text])
                sent.pullRequest = number
            }
        } catch SyncError.service(403, _), SyncError.service(404, _) {
            sent.problem = "The token can't write to pull requests, so the report is only on the \(Self.reportBranch) branch."
        }
        return sent
    }

    /// A ready message for Claude Code, for when it isn't watching a pull request.
    public func request(for sent: SentReport) throws -> String {
        let state = try state()
        return "Read the Xphone report at \(sent.page.absoluteString), fix what it says on the branch \(state.branch) "
            + "of \(state.owner)/\(state.repo), and push the fix to that same branch."
    }

    /// Opens Claude Code with the message already written.
    public static func claudePage(for request: String) -> URL {
        var parts = URLComponents(string: "https://claude.ai/code")!
        parts.queryItems = [URLQueryItem(name: "q", value: request)]
        return parts.url!
    }

    /// Where the code of a report came from.
    public func reportSource() throws -> Report.Source {
        let state = try state(), changes = try status()
        return .init(branch: state.branch, commit: state.commit, unsent: changes.added + changes.changed + changes.deleted)
    }

    // MARK: Branches

    public var branch: String? { try? state().branch }

    public func branches() async throws -> [String] {
        struct Branch: Decodable { let name: String }
        let state = try state()
        var all: [String] = []
        for page in 1...10 {
            let next: [Branch] = try await get("repos/\(state.owner)/\(state.repo)/branches?per_page=100&page=\(page)")
            all += next.map(\.name)
            if next.count < 100 { break }
        }
        return all
    }

    /// Starts a new branch at the last synced commit. Changes that aren't pushed yet come along.
    public func createBranch(_ name: String) async throws {
        var state = try state()
        guard !state.commit.isEmpty else { throw SyncError.pullFirst }
        let _: Nothing = try await send("POST", "repos/\(state.owner)/\(state.repo)/git/refs",
                                        ["ref": "refs/heads/" + name, "sha": state.commit])
        state.branch = name
        try save(state)
    }

    /// Changes the files here to another branch. Refuses while there are changes that aren't on GitHub.
    public func switchBranch(to name: String) async throws {
        let old = try state()
        guard try status().isEmpty else { throw SyncError.unpushed }
        var new = old
        new.branch = name
        // Asks, because a file could be edited while the code is on its way.
        do { _ = try await pull(.ask, from: old, to: new) } catch SyncError.conflicts { throw SyncError.unpushed }
    }

    /// Merges another branch into this one on GitHub, then pulls the result.
    public func merge(_ other: String) async throws -> Changes {
        let state = try state()
        guard try status().isEmpty else { throw SyncError.unpushed }
        do {
            let _: Nothing = try await send("POST", "repos/\(state.owner)/\(state.repo)/merges",
                                            ["base": state.branch, "head": other])
        } catch SyncError.service(409, _) {
            throw SyncError.mergeConflict(other)
        }
        return try await pull()
    }

    // MARK: Files here

    /// The project's files with the names git would give their contents. Files already on GitHub are never ignored.
    private func localFiles(tracked: [String: Entry]) throws -> [String: String] {
        var ignore = IgnoreRules()
        let fm = FileManager.default
        var result: [String: String] = [:]
        let trackedFolders = Set(tracked.keys.flatMap { path -> [String] in
            let parts = path.split(separator: "/").dropLast()
            return parts.indices.map { parts[...$0].joined(separator: "/") }
        })
        func scan(_ url: URL, _ prefix: String) throws {
            if let rules = try? String(contentsOf: url.appendingPathComponent(".gitignore"), encoding: .utf8) { ignore.add(rules, in: prefix) }
            for child in try fm.contentsOfDirectory(atPath: url.path) where !(prefix.isEmpty && [".git", ".xphone"].contains(child)) {
                let path = prefix + child, target = url.appendingPathComponent(child)
                if (try? fm.destinationOfSymbolicLink(atPath: target.path)) != nil { continue }
                var isFolder: ObjCBool = false
                guard fm.fileExists(atPath: target.path, isDirectory: &isFolder) else { continue }
                if isFolder.boolValue {
                    if trackedFolders.contains(path) || !ignore.matches(path, isFolder: true) { try scan(target, path + "/") }
                } else if tracked[path] != nil || !ignore.matches(path, isFolder: false) {
                    result[path] = try Self.name(of: target)
                }
            }
        }
        try scan(folder, "")
        return result
    }

    /// The name git gives a file's contents. Files that didn't change since the last look aren't read again.
    private static func name(of file: URL) throws -> String {
        let facts = try FileManager.default.attributesOfItem(atPath: file.path), now = Date()
        guard let size = facts[.size] as? NSNumber, let date = facts[.modificationDate] as? Date, let number = facts[.systemFileNumber] as? NSNumber else {
            return blobName(try Data(contentsOf: file, options: .mappedIfSafe))
        }
        let look = Known.Look(size: size.intValue, date: date, number: number.uint64Value)
        if let sha = known.sha(file.path, look) { return sha }
        let sha = blobName(try Data(contentsOf: file, options: .mappedIfSafe))
        // A file that just changed could change again within the same moment, so it is read again next time.
        if now.timeIntervalSince(date) > 2 { known.keep(file.path, look, sha) }
        return sha
    }
    private static let known = Known()
    private final class Known: @unchecked Sendable {
        struct Look: Equatable { let size: Int, date: Date, number: UInt64 }
        private let lock = NSLock()
        private var names: [String: (look: Look, sha: String)] = [:]
        func sha(_ path: String, _ look: Look) -> String? { lock.withLock { names[path].flatMap { $0.look == look ? $0.sha : nil } } }
        func keep(_ path: String, _ look: Look, _ sha: String) {
            lock.withLock {
                if names.count > 50_000 { names = [:] }
                names[path] = (look, sha)
            }
        }
    }

    static func blobName(_ data: Data) -> String {
        SHA1.hex(Data("blob \(data.count)\0".utf8) + data)
    }

    // MARK: GitHub

    private struct Problem: Decodable { let message: String }
    private struct Nothing: Decodable {}

    private func head(_ state: State) async throws -> String {
        struct Reference: Decodable { struct Target: Decodable { let sha: String }; let object: Target }
        let ref: Reference = try await get("repos/\(state.owner)/\(state.repo)/git/ref/heads/" + Self.escape(state.branch))
        return ref.object.sha
    }

    private struct Listing: Decodable {
        struct Item: Decodable { let path: String, mode: String, type: String, sha: String }
        let tree: [Item], truncated: Bool
    }

    /// The files of a commit, and the links and submodules, which stay as they are on GitHub.
    private func tree(_ state: State, commit: String) async throws -> ([String: Entry], leftOut: [String]) {
        let answer: Listing = try await get(state.git + "/trees/\(commit)?recursive=1")
        guard !answer.truncated else { throw SyncError.tooLarge }
        let items = answer.tree.filter { $0.type != "tree" && !$0.path.hasPrefix(".xphone/") && $0.path != ".xphone" }
        let isFile = { (item: Listing.Item) in item.type == "blob" && item.mode != "120000" }
        return (Dictionary(items.filter(isFile).map { ($0.path, Entry(sha: $0.sha, mode: $0.mode)) }) { $1 }, items.filter { !isFile($0) }.map(\.path).sorted())
    }

    /// Above this many files, everything comes as one zip. Without a token GitHub allows only 60 requests an hour.
    static let zipFrom = 40

    /// Puts files into a folder, each named after its contents.
    private func download(_ files: [(String, String)], commit: String, _ state: State, to target: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var missing = files
        if files.count > Self.zipFrom {
            let archive = target.appendingPathComponent("all.zip"), unpacked = target.appendingPathComponent("all")
            try await load("GET", "repos/\(state.owner)/\(state.repo)/zipball/\(commit)", nil).write(to: archive)
            // GitHub can leave files out of the zip or change their line ends. Those are fetched one by one, as is
            // everything if the zip can't be read.
            if let folder = try? Unzip.unpack(archive, to: unpacked) {
                missing = files.filter { path, sha in
                    let file = folder.appendingPathComponent(path), place = target.appendingPathComponent(sha)
                    if fm.fileExists(atPath: place.path) { return false }
                    guard let data = try? Data(contentsOf: file), Self.blobName(data) == sha else { return true }
                    return (try? fm.moveItem(at: file, to: place)) == nil
                }
            }
            try? fm.removeItem(at: archive)
            try? fm.removeItem(at: unpacked)
        }
        var seen: Set<String> = []
        try await download(missing.filter { seen.insert($0.1).inserted }, state) { path, sha, data in
            try data.write(to: target.appendingPathComponent(sha))
        }
    }

    private func download(_ files: [(String, String)], _ state: State, _ use: (String, String, Data) throws -> Void) async throws {
        struct Blob: Decodable { let content: String }
        try await withThrowingTaskGroup(of: (String, String, Data).self) { group in
            var waiting = files[...]
            func startNext() {
                guard let (path, sha) = waiting.popFirst() else { return }
                group.addTask {
                    let blob: Blob = try await get("repos/\(state.owner)/\(state.repo)/git/blobs/\(sha)")
                    guard let data = Data(base64Encoded: blob.content, options: .ignoreUnknownCharacters),
                          Self.blobName(data) == sha else { throw SyncError.damaged(path) }
                    return (path, sha, data)
                }
            }
            for _ in 0..<8 { startNext() }
            while let (path, sha, data) = try await group.next() {
                try use(path, sha, data)
                startNext()
            }
        }
    }

    private static func escape(_ path: String) -> String {
        path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~/"))) ?? path
    }

    private func get<T: Decodable>(_ path: String) async throws -> T { try await send("GET", path, nil) }

    private func send<T: Decodable>(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> T {
        let data = try await load(method, path, body)
        return try JSONDecoder().decode(T.self, from: data.isEmpty ? Data("{}".utf8) : data)
    }

    private func load(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://api.github.com/" + path)!)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Xphone", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await http(request)
        guard (200..<300).contains(response.statusCode) else {
            let text = (try? JSONDecoder().decode(Problem.self, from: data))?.message ?? "no details"
            throw SyncError.service(response.statusCode, text)
        }
        return data
    }
}

/// The rules of a project's `.gitignore` files. As in git, the last rule that fits a path decides.
struct IgnoreRules {
    private struct Rule { let pattern: String, folder: String, isPath, folderOnly, bringsBack: Bool }
    private var rules: [Rule] = []

    init(_ text: String = "") {
        add(".DS_Store\n.build/\nDerivedData/\nxcuserdata/", in: "")
        add(text, in: "")
    }

    /// Adds the rules of the `.gitignore` in a folder, which count only inside it. `folder` ends in a slash, or is empty.
    mutating func add(_ text: String, in folder: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            var pattern = line.trimmingCharacters(in: .whitespaces)
            let bringsBack = pattern.hasPrefix("!")
            if bringsBack { pattern.removeFirst() }
            if pattern.hasPrefix("\\#") || pattern.hasPrefix("\\!") { pattern.removeFirst() } else if pattern.hasPrefix("#") { continue }
            let folderOnly = pattern.hasSuffix("/")
            if folderOnly { pattern.removeLast() }
            if pattern.hasPrefix("**/"), !pattern.dropFirst(3).contains("/") { pattern = String(pattern.dropFirst(3)) }
            guard !pattern.isEmpty else { continue }
            let isPath = pattern.contains("/")
            if pattern.hasPrefix("/") { pattern.removeFirst() }
            rules.append(Rule(pattern: pattern, folder: folder, isPath: isPath, folderOnly: folderOnly, bringsBack: bringsBack))
        }
    }

    func matches(_ path: String, isFolder: Bool) -> Bool {
        let name = (path as NSString).lastPathComponent
        let last = rules.last { rule in
            (isFolder || !rule.folderOnly) && path.hasPrefix(rule.folder)
                && Glob.matches(rule.pattern, rule.isPath ? String(path.dropFirst(rule.folder.count)) : name)
        }
        return last.map { !$0.bringsBack } ?? false
    }
}

enum Glob {
    /// `*`, `?` and `[a-z]` stay inside one folder; `**` can cross folders.
    static func matches(_ pattern: String, _ text: String) -> Bool {
        var expression = "", rest = pattern[...]
        while let next = rest.first {
            if rest.hasPrefix("**/") { expression += "(.*/)?"; rest = rest.dropFirst(3); continue }
            if rest.hasPrefix("**") { expression += ".*"; rest = rest.dropFirst(2); continue }
            if next == "[", let end = rest.dropFirst(2).firstIndex(of: "]") {
                let set = rest[rest.index(after: rest.startIndex)..<end].replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
                expression += "[" + (set.hasPrefix("!") ? "^" + set.dropFirst() : set) + "]"
                rest = rest[rest.index(after: end)...]
                continue
            }
            switch next {
            case "*": expression += "[^/]*"
            case "?": expression += "[^/]"
            default: expression += NSRegularExpression.escapedPattern(for: String(next))
            }
            rest = rest.dropFirst()
        }
        return text.range(of: "^\(expression)$", options: .regularExpression) != nil
    }
}

/// Git names files by SHA-1. The slow version here is for the tests on Linux, which don't have Apple's fast one.
enum SHA1 {
    static func hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return slowHex(data)
        #endif
    }

    static func slowHex(_ data: Data) -> String {
        var state: [UInt32] = [0x6745_2301, 0xefcd_ab89, 0x98ba_dcfe, 0x1032_5476, 0xc3d2_e1f0]
        var bytes = [UInt8](data)
        let bits = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: bits >> UInt64(shift))) }

        var words = [UInt32](repeating: 0, count: 80)
        func rotate(_ value: UInt32, _ count: UInt32) -> UInt32 { value << count | value >> (32 - count) }
        for block in stride(from: 0, to: bytes.count, by: 64) {
            for index in 0..<16 {
                let at = block + index * 4
                words[index] = UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
            }
            for index in 16..<80 {
                words[index] = rotate(words[index - 3] ^ words[index - 8] ^ words[index - 14] ^ words[index - 16], 1)
            }
            var (a, b, c, d, e) = (state[0], state[1], state[2], state[3], state[4])
            for index in 0..<80 {
                let (mix, key): (UInt32, UInt32)
                switch index {
                case ..<20: (mix, key) = (b & c | ~b & d, 0x5a82_7999)
                case ..<40: (mix, key) = (b ^ c ^ d, 0x6ed9_eba1)
                case ..<60: (mix, key) = (b & c | b & d | c & d, 0x8f1b_bcdc)
                default: (mix, key) = (b ^ c ^ d, 0xca62_c1d6)
                }
                let next = rotate(a, 5) &+ mix &+ e &+ key &+ words[index]
                (e, d, c, b, a) = (d, c, rotate(b, 30), a, next)
            }
            for (index, value) in [a, b, c, d, e].enumerated() { state[index] &+= value }
        }
        return state.map { String(format: "%08x", $0) }.joined()
    }
}
