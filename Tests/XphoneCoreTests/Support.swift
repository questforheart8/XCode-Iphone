import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import XphoneCore

/// Stands in for the compiler: records arguments and writes the output it is told to.
final class FakeCompiler: Compiler {
    var swiftResult = ToolResult(exitCode: 0, log: "")
    var executable = FakeCompiler.machO(platform: 2)
    private(set) var swiftCalls: [[String]] = [], clangCalls: [[String]] = [], linkCalls: [[String]] = []
    /// The text of every file given to the Swift compiler, by name.
    private(set) var swiftTexts: [String: String] = [:]

    func compileSwift(_ arguments: [String]) throws -> ToolResult {
        swiftCalls.append(arguments)
        for path in arguments where path.hasSuffix(".swift") {
            swiftTexts[(path as NSString).lastPathComponent] = try String(contentsOfFile: path, encoding: .utf8)
        }
        if swiftResult.exitCode == 0 { try Data().write(to: output(arguments)) }
        return swiftResult
    }
    func compileC(_ arguments: [String]) throws -> ToolResult {
        clangCalls.append(arguments)
        try Data().write(to: output(arguments))
        return ToolResult(exitCode: 0, log: "")
    }
    func link(_ arguments: [String]) throws -> ToolResult {
        linkCalls.append(arguments)
        try executable.write(to: output(arguments))
        return ToolResult(exitCode: 0, log: "")
    }
    private func output(_ arguments: [String]) -> URL { URL(fileURLWithPath: arguments[arguments.lastIndex(of: "-o")! + 1]) }

    static func machO(platform: UInt32, cpu: UInt32 = 0x0100_000c) -> Data {
        let words: [UInt32] = [0xfeed_facf, cpu, 0, 2, 1, 24, 0, 0, 0x32, 24, platform, 0, 0, 0]
        return Data(words.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * UInt32($0))) } })
    }
}

class FolderTestCase: XCTestCase {
    private(set) var root: URL!
    var folder: URL { root.appendingPathComponent("My App") }
    let layout = SDKLayout(sdk: nil, sdkVersion: "26.5", swiftResources: URL(fileURLWithPath: "/swift"),
                           moduleCache: FileManager.default.temporaryDirectory.appendingPathComponent("xphone-test-cache"))

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("xphone-tests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ text: String = "") throws { try write(path, Data(text.utf8)) }
    func write(_ path: String, _ data: Data) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    func text(_ path: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8) }
    func assertThrows<E: Error & Equatable>(_ expected: E, _ body: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual($0 as? E, expected, line: line) }
    }
    func assertThrows<E: Error & Equatable>(_ expected: E, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("nothing was thrown", line: line) } catch { XCTAssertEqual(error as? E, expected, line: line) }
    }
}

/// A small GitHub that lives in memory.
final class FakeGitHub: @unchecked Sendable {
    struct Commit { var tree: [String: String], parents: [String], message: String }
    private let lock = NSLock()
    var blobs: [String: Data] = [:], trees: [String: [String: String]] = [:], commits: [String: Commit] = [:]
    var branches: [String: String] = [:]
    var pullRequests: [Int: String] = [:], reviews: [(Int, String)] = []
    var refusesReviews = false, isPrivate = false
    /// Runs before each answer, to change things while a request is on its way.
    var onRequest: ((URLRequest) -> Void)?
    var requests: [String] = []
    /// Files that the zip leaves out, as `export-ignore` does.
    var notInZip: Set<String> = []

    @discardableResult
    func commit(_ branch: String, _ changes: [String: String?]) -> String {
        var tree = branches[branch].map { commits[$0]!.tree } ?? [:]
        for (path, text) in changes { tree[path] = text.map { store(Data($0.utf8)) } }
        let sha = add(Commit(tree: tree, parents: branches[branch].map { [$0] } ?? [], message: ""))
        branches[branch] = sha
        return sha
    }
    func file(_ branch: String, _ path: String) -> String? {
        branches[branch].flatMap { commits[$0]?.tree[path] }.flatMap { blobs[$0] }.map { String(decoding: $0, as: UTF8.self) }
    }
    private func store(_ data: Data) -> String {
        let sha = GitHubSync.blobName(data)
        blobs[sha] = data
        return sha
    }
    private func add(_ commit: Commit) -> String {
        let sha = SHA1.hex(Data("commit \(commits.count)".utf8))
        commits[sha] = commit
        return sha
    }
    private func isAncestor(_ old: String, of new: String) -> Bool {
        old == new || commits[new]!.parents.contains { isAncestor(old, of: $0) }
    }

    var http: HTTP { { request in
        self.lock.withLock { self.requests.append((request.httpMethod ?? "GET") + " " + request.url!.path) }
        self.onRequest?(request)
        let (code, body) = self.lock.withLock { self.answer(request) }
        if let data = body as? Data { return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!) }
        let data = try JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
        return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    } }

    private func answer(_ request: URLRequest) -> (Int, Any) {
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        let path = String(parts.path.dropFirst("/repos/me/app".count)), method = request.httpMethod ?? "GET"
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let missing = (404, ["message": "Not Found"] as Any)
        guard parts.path.hasPrefix("/repos/me/app") else { return missing }
        func after(_ prefix: String) -> String? { path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil }

        if method == "GET" {
            if path == "" { return (200, ["default_branch": "main", "private": isPrivate]) }
            if path == "/branches" { return (200, branches.keys.sorted().map { ["name": $0] }) }
            if let name = after("/git/ref/heads/") { return branches[name].map { (200, ["object": ["sha": $0]]) } ?? missing }
            if let sha = after("/git/trees/") {
                return (200, ["truncated": false, "tree": (commits[sha]?.tree ?? trees[sha]!).map { ["path": $0.key, "sha": $0.value, "mode": "100644", "type": "blob"] }])
            }
            if let sha = after("/git/blobs/") { return (200, ["content": blobs[sha]!.base64EncodedString(options: .lineLength64Characters)]) }
            if let sha = after("/zipball/") {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zipball-\(UUID().uuidString)"), zip = folder.appendingPathExtension("zip")
                defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: zip) }
                for (path, blob) in commits[sha]!.tree where !notInZip.contains(path) {
                    let file = folder.appendingPathComponent(path)
                    try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try! blobs[blob]!.write(to: file)
                }
                try! Zip.pack(folder: folder, as: "me-app-1234567", executables: [], to: zip)
                return (200, try! Data(contentsOf: zip))
            }
            if let sha = after("/git/commits/") { return (200, ["sha": sha, "tree": ["sha": "tree-of-" + sha]]) }
            if path == "/commits" {
                var list: [Any] = [], next = parts.queryItems?.first { $0.name == "sha" }?.value.flatMap { branches[$0] }
                while let sha = next {
                    list.append(["sha": sha, "commit": ["message": commits[sha]!.message, "author": ["name": "Ann", "date": "2026-01-01T00:00:00Z"]]])
                    next = commits[sha]!.parents.first
                }
                return (200, list)
            }
            if let sha = after("/commits/"), let commit = commits[sha] {
                let old = commit.parents.first.map { commits[$0]!.tree } ?? [:]
                let changed = commit.tree.filter { old[$0.key] != $0.value }.keys.sorted()
                return (200, ["files": changed.map { ["filename": $0, "status": old[$0] == nil ? "added" : "modified", "patch": "+ x"] }])
            }
            if let name = after("/commits/") {
                return (200, ["commit": ["committer": ["date": name == "main" ? "2026-01-01T00:00:00Z" : "2026-02-01T00:00:00Z"]]])
            }
            if path == "/pulls" {
                let head = parts.queryItems?.first { $0.name == "head" }?.value ?? ""
                return (200, pullRequests.filter { "me:" + $0.value == head }.map { ["number": $0.key] })
            }
            return missing
        }
        switch path {
        case "/git/blobs": return (201, ["sha": store(Data(base64Encoded: body["content"] as! String)!)])
        case "/git/trees":
            var tree = (body["base_tree"] as? String).map { trees[$0] ?? commits[String($0.dropFirst("tree-of-".count))]!.tree } ?? [:]
            for item in body["tree"] as! [[String: Any]] {
                tree[item["path"] as! String] = (item["content"] as? String).map { store(Data($0.utf8)) } ?? item["sha"] as? String
            }
            let sha = "tree\(trees.count)"
            trees[sha] = tree
            return (201, ["sha": sha])
        case "/git/commits":
            return (201, ["sha": add(Commit(tree: trees[body["tree"] as! String]!, parents: body["parents"] as! [String], message: body["message"] as! String))])
        case "/git/refs":
            let name = String((body["ref"] as! String).dropFirst("refs/heads/".count))
            guard branches[name] == nil else { return (422, ["message": "Reference already exists"]) }
            branches[name] = body["sha"] as? String
            return (201, ["ref": name])
        case "/merges":
            let base = body["base"] as! String, head = body["head"] as! String
            let mine = commits[branches[base]!]!.tree, theirs = commits[branches[head]!]!.tree
            if theirs.contains(where: { mine[$0.key] != nil && mine[$0.key] != $0.value }) { return (409, ["message": "Merge conflict"]) }
            branches[base] = add(Commit(tree: mine.merging(theirs) { a, _ in a }, parents: [branches[base]!, branches[head]!], message: "Merge"))
            return (201, [:] as [String: Any])
        default: break
        }
        if let name = after("/git/refs/heads/") {
            let sha = body["sha"] as! String
            guard isAncestor(branches[name]!, of: sha) else { return (422, ["message": "Update is not a fast forward"]) }
            branches[name] = sha
            return (200, ["ref": name])
        }
        if let number = after("/pulls/").flatMap({ Int($0.prefix { $0.isNumber }) }) {
            guard !refusesReviews else { return (403, ["message": "Resource not accessible by personal access token"]) }
            reviews.append((number, body["body"] as! String))
            return (200, ["id": 1])
        }
        return missing
    }
}
