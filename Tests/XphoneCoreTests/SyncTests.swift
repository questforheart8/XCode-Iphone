import Foundation
import XCTest
@testable import XphoneCore

final class SyncTests: FolderTestCase {
    private let hub = FakeGitHub()
    private var sync: GitHubSync { GitHubSync(folder: folder, token: "t", http: hub.http) }
    private let versions = Report.Versions(device: "iOS 26.5")

    private func start() async throws {
        hub.commit("main", ["App.swift": "one", "a/b.txt": "b", ".gitignore": "*.log\n/out/\n"])
        try await sync.connect(to: "https://github.com/me/app.git")
        try await sync.pull()
    }

    func testPullAndPush() async throws {
        try await start()
        XCTAssertEqual(text("a/b.txt"), "b")
        XCTAssertTrue(try sync.status().isEmpty)
        try write("App.swift", "two")
        try write("new.swift", "n")
        try write("x.log", "ignored")
        try write("out/y", "ignored")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a/b.txt"))
        XCTAssertEqual(try sync.status(), .init(added: ["new.swift"], changed: ["App.swift"], deleted: ["a/b.txt"]))
        try await sync.push(message: "Change")
        XCTAssertEqual(hub.file("main", "App.swift"), "two")
        XCTAssertEqual(hub.commits[hub.branches["main"]!]!.tree.keys.sorted(), [".gitignore", "App.swift", "new.swift"])
        XCTAssertTrue(try sync.status().isEmpty)
        await assertThrows(GitHubSync.SyncError.nothingToPush) { try await self.sync.push(message: "Again") }
    }

    func testHistory() async throws {
        try await start()
        try write("App.swift", "two")
        try await sync.push(message: "Change it\n\nMore")
        let versions = try await sync.history()
        XCTAssertEqual(versions.map(\.title), ["Change it", ""])
        XCTAssertEqual(versions[0].id, sync.syncedVersion)
        XCTAssertEqual(versions[0].date, Date(timeIntervalSince1970: 1_767_225_600))
        let files = try await sync.files(of: versions[0].id)
        XCTAssertEqual(files, [.init(path: "App.swift", status: "modified", patch: "+ x")])
    }

    func testIgnoreRules() async throws {
        try await start()
        try write(".gitignore", "*.log\n!keep.log\n/out/\nbuild[0-9]\n**/tmp\ndocs/**/x\n\\#a\n")
        try write("Sub/.gitignore", "/local\n*.gen\n!*.log\n")
        for path in ["a.log", "keep.log", "build1", "buildx", "a/tmp/y", "docs/1/2/x", "#a", "Sub/local", "Sub/In/local", "Sub/b.gen", "c.gen", "Sub/d.log", "out/z", "In/out/z"] { try write(path) }
        XCTAssertEqual(try sync.status().added.sorted(), ["In/out/z", "Sub/.gitignore", "Sub/In/local", "Sub/d.log", "buildx", "c.gen", "keep.log"])
    }

    func testSeeingAndUndoingChanges() async throws {
        try await start()
        try write("App.swift", "one\ntwo\n")
        try write("new.swift", "n")
        try write("picture", Data([0, 1]))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a/b.txt"))
        let change = try await sync.changedLines("App.swift"), gone = try await sync.changedLines("a/b.txt"), picture = try await sync.changedLines("picture")
        XCTAssertEqual(change?.text, "  one\n+ two\n")
        XCTAssertEqual(gone?.text, "- b\n")
        XCTAssertNil(picture)
        for path in ["App.swift", "new.swift", "a/b.txt", "picture"] { try await sync.restore(path) }
        XCTAssertEqual(text("App.swift"), "one")
        XCTAssertEqual(text("a/b.txt"), "b")
        XCTAssertNil(text("new.swift"))
        XCTAssertTrue(try sync.status().isEmpty)
        await assertThrows(GitHubSync.SyncError.unchanged("App.swift")) { try await self.sync.restore("App.swift") }
    }

    /// The project file lists the files, so it goes back with them.
    func testUndoKeepsTheProjectFileRight() async throws {
        let project = "{ objects = {\n\t\tP = {isa = PBXProject; mainGroup = G; targets = (T, ); };\n\t\tG = {isa = PBXGroup; children = (\n\t\t\tR,\n\t\t); sourceTree = \"<group>\"; };\n"
            + "\t\tR = {isa = PBXFileReference; path = A.swift; sourceTree = \"<group>\"; };\n\t\tB = {isa = PBXBuildFile; fileRef = R; };\n"
            + "\t\tS = {isa = PBXSourcesBuildPhase; files = (\n\t\t\tB,\n\t\t); };\n\t\tT = {isa = PBXNativeTarget; name = App; productType = \"com.apple.product-type.application\"; buildPhases = (S, ); };\n\t}; rootObject = P; }"
        hub.commit("main", ["App.xcodeproj/project.pbxproj": project, "A.swift": "@main struct A {}", "notes.md": "n"])
        try await sync.connect(to: "me/app")
        try await sync.pull()
        for name in ["A.swift", "notes.md"] {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.removeItem(at: url)
            var editor = try XCTUnwrap(ProjectEditor(folder))
            try editor.remove(url)
        }
        XCTAssertThrowsError(try Project.read(folder))
        try await sync.restore("A.swift")
        try await sync.restore("notes.md")
        XCTAssertEqual(try Project.read(folder).swiftFiles.map(\.lastPathComponent), ["A.swift"])
        XCTAssertFalse(text("App.xcodeproj/project.pbxproj")!.contains("notes.md"))
        try write("B.swift", "let b = 1")
        var editor = try XCTUnwrap(ProjectEditor(folder))
        try editor.add(folder.appendingPathComponent("B.swift"))
        try await sync.restore("B.swift")
        XCTAssertFalse(text("App.xcodeproj/project.pbxproj")!.contains("B.swift"))
    }

    func testLineChanges() {
        let old = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let new = old.replacingOccurrences(of: "line 5\n", with: "five\n").replacingOccurrences(of: "line 15\n", with: "") + "end\n"
        let change = TextDiff(from: old, to: new, around: 1)
        XCTAssertEqual(change.text, "  line 4\n- line 5\n+ five\n  line 6\n...\n  line 14\n- line 15\n  line 16\n...\n  line 20\n+ end\n")
        XCTAssertEqual([change.added, change.removed], [2, 2])
        XCTAssertEqual(change.lines.first { $0.text == "line 16" }?.old, 16)
        XCTAssertEqual(change.lines.first { $0.text == "line 16" }?.new, 15)
        XCTAssertTrue(TextDiff(from: "a", to: "a\n").isOnlyInvisible)
        XCTAssertEqual(TextDiff(from: "a\r\nb", to: "a\r\nc").removed, 1)
        XCTAssertTrue(TextDiff(from: "", to: "").lines.isEmpty)
        // Texts that share nothing must not take long.
        let long = { (name: String) in (0..<20_000).map { name + "\($0)" }.joined(separator: "\n") }
        XCTAssertEqual(TextDiff(from: long("a"), to: long("b")).added, 20_000)
    }

    func testUndoingOneChange() async throws {
        for (old, new) in [("a\nb\nc\nd\ne\n", "a\nB\nc\nd\nx\ny\ne\n"), ("a\nb\nc\nd", "b\nc\nd\ne\n"), ("a\nb\nc\n", "a\n"), ("a\r\nb\r\n", "a\r\nc\r\nb\r\nd"), ("x\n\nx\n", "x\nx\n")] {
            var text = new, steps = 0
            // Taking back one change after the other ends at the old text, whichever comes first.
            for first in [true, false] {
                (text, steps) = (new, 0)
                while case let shown = TextDiff(from: old, to: text), !shown.lines.isEmpty, let line = first ? shown.lines.first(where: { shown.changeStarts.contains($0.id) }) : shown.lines.last(where: { shown.changeStarts.contains($0.id) }), steps < 9 {
                    text = TextDiff.undoing(shown.change(of: line), from: old, to: text)
                    steps += 1
                }
                XCTAssertEqual(text, old)
            }
        }
        try await start()
        try write("App.swift", "zero\none\ntwo\n")
        let shown = try await sync.changedLines("App.swift"), diff = try XCTUnwrap(shown)
        XCTAssertEqual(diff.changeStarts.count, 2)
        try await sync.undo(diff.change(of: diff.lines[0]), in: "App.swift", shown: diff)
        XCTAssertEqual(text("App.swift"), "one\ntwo\n")
        await assertThrows(GitHubSync.SyncError.changedAgain) { try await self.sync.undo(diff.change(of: diff.lines[0]), in: "App.swift", shown: diff) }
    }

    func testBothSidesChanged() async throws {
        try await start()
        try write("App.swift", "mine")
        hub.commit("main", ["App.swift": "theirs", "a/b.txt": "b2"])
        let isNew = try await sync.hasNews()
        XCTAssertTrue(isNew)
        await assertThrows(GitHubSync.SyncError.conflicts(["App.swift"])) { try await self.sync.pull() }
        XCTAssertEqual(text("a/b.txt"), "b", "nothing may change when there is a conflict")
        await assertThrows(GitHubSync.SyncError.pullFirst) { try await self.sync.push(message: "x") }

        // Work from both sides can be kept by sending this side as a branch of its own.
        try await sync.push(message: "From the phone", toNewBranch: "phone")
        XCTAssertEqual(hub.file("phone", "App.swift"), "mine")
        XCTAssertEqual(hub.file("main", "App.swift"), "theirs")
        XCTAssertEqual(sync.branch, "phone")
        await assertThrows(GitHubSync.SyncError.mergeConflict("main")) { _ = try await self.sync.merge("main") }

        try await sync.switchBranch(to: "main")
        XCTAssertEqual(text("App.swift"), "theirs")
        try write("App.swift", "mine again")
        hub.commit("main", ["App.swift": "theirs again"])
        try await sync.pull(.mine)
        XCTAssertEqual(text("App.swift"), "mine again")
        try await sync.push(message: "Mine wins")
        XCTAssertEqual(hub.file("main", "App.swift"), "mine again")
    }

    func testBranches() async throws {
        try await start()
        hub.commit("claude/fix", ["App.swift": "one", "fix.swift": "f"])
        let newest = try await sync.recentBranches().map(\.name)
        XCTAssertEqual(newest, ["claude/fix", "main"])
        let merged = try await sync.merge("claude/fix")
        XCTAssertEqual(merged.added, ["fix.swift"])
        try write("App.swift", "local")
        await assertThrows(GitHubSync.SyncError.unpushed) { try await self.sync.switchBranch(to: "claude/fix") }
        try await sync.createBranch("next")
        XCTAssertEqual(try sync.status().changed, ["App.swift"])
    }

    func testReport() async throws {
        try await start()
        try write("App.swift", "edited")
        let app = folder.appendingPathComponent("App.swift").path
        let log = "\(app):3:7: error: cannot find 'x' in scope\n/private/var/mobile/Containers/Data/Application/1-2/tmp/Build/x.o\n"
        let report = Report.build(folder, error: BuildError.compileFailed(Diagnostic.parse(log), log: log), warnings: ["w"], log: log,
                                  source: try sync.reportSource(), versions: versions)
        XCTAssertTrue(report.text.contains("- `App.swift:3:7` cannot find 'x' in scope"), report.text)
        XCTAssertTrue(report.text.contains("not on GitHub yet: `App.swift`"))
        XCTAssertFalse((report.text + report.log).contains("/var/"), report.log)
        XCTAssertFalse((report.text + report.log).contains(root.path))

        let first = try await sync.send(report)
        XCTAssertNil(first.pullRequest)
        XCTAssertEqual(hub.file("xphone-reports", "main/report.md"), report.text)
        XCTAssertEqual(hub.commits[hub.branches["xphone-reports"]!]!.tree.count, 2, "the report branch holds no code")
        XCTAssertEqual(hub.file("main", "App.swift"), "one", "a report must not touch the code")

        hub.pullRequests[7] = "main"
        let second = try await sync.send(report)
        XCTAssertEqual(second.pullRequest, 7)
        XCTAssertTrue(hub.reviews[0].1.contains("log.txt"))
        hub.refusesReviews = true
        let third = try await sync.send(report)
        XCTAssertNotNil(third.problem)

        let page = GitHubSync.claudePage(for: try sync.request(for: third)).absoluteString
        XCTAssertTrue(page.hasPrefix("https://claude.ai/code?q=Read%20the%20Xphone%20report"), page)
    }

    func testRepositoryNames() {
        XCTAssertNoThrow(try GitHubSync.parse("github.com/me/my.app"))
        for bad in ["me", "me/..", "me/a/b", "me/a b", "https://example.com/me/a"] { XCTAssertThrowsError(try GitHubSync.parse(bad), bad) }
    }

    /// A file path from GitHub may not lead out of the project.
    func testPathsStayInTheProject() async throws {
        hub.commit("main", ["../neighbour.txt": "x"])
        try await sync.connect(to: "me/app")
        do { try await sync.pull(); XCTFail("pulled a file outside the project") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("neighbour.txt").path))
    }

    func testCrashReport() throws {
        let header = #"{"app_name":"Cat","bug_type":"309"}"#
        let body = """
        {"procName":"Cat","captureTime":"2026-12-24 10:00:00 +0000","osVersion":{"train":"iPhone OS 26.5"},"bundleInfo":{"CFBundleIdentifier":"com.me.cat"},
        "exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"termination":{"namespace":"SIGNAL","indicator":"Trace/BPT trap: 5","code":5},
        "asi":{"libswiftCore.dylib":["Fatal error: Index out of range"]},"faultingThread":1,
        "threads":[{"frames":[]},{"triggered":true,"frames":[{"imageIndex":0,"imageOffset":1234,"symbol":"$s3Cat4boomyyF","symbolLocation":8},{"imageIndex":0,"imageOffset":99}]}],
        "usedImages":[{"name":"Cat"}]}
        """
        let crash = try CrashReport(Data((header + "\n" + body).utf8))
        XCTAssertEqual(crash.bundleIdentifier, "com.me.cat")
        let text = crash.lines.joined(separator: "\n")
        for part in ["EXC_BREAKPOINT, SIGTRAP", "Index out of range", "0  Cat  Cat.boom() -> () + 8", "1  Cat  offset 99"] {
            XCTAssertTrue(text.contains(part), text)
        }
        XCTAssertThrowsError(try CrashReport(Data("hello".utf8)))
        XCTAssertThrowsError(try CrashReport(Data((header + "\n{}").utf8)))
    }
}

final class EditorTests: FolderTestCase {
    func testHighlighter() {
        let text = "// let\nlet a = \"x\\\"y\" + 0x1F /* b */ @State var c: Text"
        let parts = Highlighter.parts(of: text, fileExtension: "swift").map { ((text as NSString).substring(with: $0.range), $0.kind) }
        XCTAssertEqual(parts.map(\.0), ["// let", "let", "\"x\\\"y\"", "0x1F", "/* b */", "@State", "var", "Text"])
        XCTAssertEqual(parts.map(\.1), [.comment, .keyword, .string, .number, .comment, .attribute, .keyword, .type])
        XCTAssertTrue(Highlighter.parts(of: text, fileExtension: "md").isEmpty)
    }

    func testCompletion() {
        var index = CompletionIndex(sdkNames: ["NavigationStack", "NavigationView", "padding"])
        index.setProject(["struct NavBar {}\nlet padX = 1"])
        XCTAssertEqual(index.suggestions(for: "Nav"), ["NavBar", "NavigationView", "NavigationStack"])
        XCTAssertEqual(index.suggestions(for: "pad"), ["padX", "padding"])
        XCTAssertEqual(index.suggestions(for: "navigations"), ["NavigationStack"])
        XCTAssertEqual(index.suggestions(for: "N"), [])
        XCTAssertEqual(CompletionIndex.declared(in: "  public func onTap(count: Int)\n  public var _hidden: Int", isHeader: false), ["onTap"])
    }

    func testReplaceNeedsOneMatch() throws {
        try write("a.txt", "x y x")
        let scope = FileScope(folder), file = folder.appendingPathComponent("a.txt")
        assertThrows(FileScope.ScopeError.editNotUnique("a.txt", 2)) { try scope.replace("x", with: "z", in: file) }
        try scope.replace("y", with: "z", in: file)
        XCTAssertEqual(text("a.txt"), "x z x")
        XCTAssertEqual(try scope.search("Z", in: folder), [.init(path: "a.txt", line: 1, text: "x z x")])
    }
}
