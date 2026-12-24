import Foundation
import XCTest
@testable import XphoneCore

private final class Host: TerminalHost, @unchecked Sendable {
    let hub: FakeGitHub
    var built: [String] = [], opened: [URL] = []
    init(_ hub: FakeGitHub) { self.hub = hub }
    func build(_ folder: URL, print: @escaping @Sendable (String) -> Void) async throws -> URL {
        built.append(folder.lastPathComponent)
        return URL(fileURLWithPath: "/tmp/App.ipa")
    }
    func clean() async throws {}
    func export(_ file: URL) async throws {}
    func open(_ url: URL) async throws { opened.append(url) }
    func sendReport(of project: URL) async throws -> Bool { true }
    func gitHub(for folder: URL) async -> GitHubSync { GitHubSync(folder: folder, token: nil, http: hub.http) }
}

private final class Output: @unchecked Sendable { var lines: [String] = [] }

/// Everything here runs in Xphone's own command line, inside a temporary folder. No real shell is involved.
final class TerminalTests: FolderTestCase {
    private var host: Host!, terminal: Terminal!
    override func setUpWithError() throws {
        try super.setUpWithError()
        host = Host(FakeGitHub())
        terminal = Terminal(root: root, host: host)
    }
    @discardableResult
    private func run(_ line: String) async -> String {
        let output = Output()
        await terminal.run(line) { output.lines.append($0) }
        return output.lines.joined(separator: "\n")
    }
    private func check(_ line: String, _ expected: String, at source: UInt = #line) async {
        let result = await run(line)
        XCTAssertEqual(result, expected, line: source)
    }

    func testFiles() async throws {
        try write("a.swift", "let a = 1\nText(\"hi\")\n")
        try write("b.swift", "let b = 2\n")
        try write("sub/c.txt", "z\ny\nx\n")
        await check("cd 'My App' && pwd", "/My App")
        await check("ls", "a.swift\nb.swift\nsub/")
        await check("ls *.swift | wc -l", "2")
        await check("cat *.swift | grep -n let", "1:let a = 1\n3:let b = 2")
        await check("grep -r Text", "a.swift:Text(\"hi\")")
        await check("sort sub/c.txt | head -2", "x\ny")
        await check("find . -name '*.txt'", "./sub/c.txt")
        await check("echo one > n.txt; echo two >> n.txt; tail -n 1 n.txt", "two")
        await check("mkdir -p d/e && cp a.swift d/e && mv d/e/a.swift d/x.swift && cat d/x.swift | wc -l", "2")
        await check("rm d", "d is a folder. Use rm -r to delete it and everything in it.")
        await check("cp -r sub sub", "sub can't go into itself.")
        await check("zip s.zip sub && unzip s.zip back && ls back", "Unpacked into My App/back\nsub/")
    }

    func testStaysInside() async throws {
        await check("cd ..", ".. is outside this folder.")
        await check("cat ../other.txt", "../other.txt is outside this folder.")
    }

    func testMistakes() async {
        await check("ls |", "A command is missing.")
        await check("echo 'a", "A closing ' is missing.")
        await check("echo a >", "A file name is missing after >.")
        await check("python x.py", "python can't run here, because iOS can't start other programs. Type help for the commands.")
        await check("nope", "nope: unknown command. Type help for the list.")
        await check("build", "Go into a project first, for example: cd MyApp")
        await check("", "")
    }

    func testProjectCommands() async throws {
        host.hub.commit("main", ["App.swift": "one"])
        await check("git clone me/app", "Copied 1 files into app")
        await check("git status", "me/app, branch main\nNo changes.")
        await check("echo two > App.swift && git push \"Second version\"", "changed  App.swift\nPushed.")
        XCTAssertEqual(host.hub.file("main", "App.swift"), "two\n")
        await check("echo more >> App.swift && git diff", "--- App.swift\n  two\n+ more")
        await check("mkdir b && cd b && git diff .", "No changes.")
        await check("git restore ../App.swift; cd ..; rm -r b; git status", "App.swift is as it was at the last pull or push.\nme/app, branch main\nNo changes.")
        await check("app", "This project has no Xcode project file.")
        host.hub.commit("main", ["App.swift": "three"])
        await check("sync", "changed  App.swift\n\nBuilt App.ipa")
        await check("export && report", "Built App.ipa\nSent.")
        XCTAssertEqual(host.built, ["app", "app"])
        await run("claude")
        XCTAssertEqual(host.opened, [URL(string: "https://claude.ai/code")!])
        await check("echo four > App.swift && git push --new-branch phone \"Mine\" && git branch",
                    "changed  App.swift\nPushed to the new branch phone.\n  main\n* phone")
    }
}
