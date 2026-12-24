import XCTest
@testable import XphoneCore

/// Stands in for the compiler: records arguments and writes the output it is told to.
private final class FakeCompiler: Compiler {
    var swiftResult = ToolResult(exitCode: 0, log: "")
    var executable = FakeCompiler.machO(platform: 2)
    private(set) var swiftArguments: [String] = [], linkArguments: [String] = []

    func compileSwift(_ arguments: [String]) throws -> ToolResult {
        swiftArguments = arguments
        if swiftResult.exitCode == 0 { try Data().write(to: URL(fileURLWithPath: arguments.last!)) }
        return swiftResult
    }
    func link(_ arguments: [String]) throws -> ToolResult {
        linkArguments = arguments
        try executable.write(to: URL(fileURLWithPath: arguments.last!))
        return ToolResult(exitCode: 0, log: "")
    }
    static func machO(platform: UInt32, cpu: UInt32 = 0x0100_000c) -> Data {
        let words: [UInt32] = [0xfeed_facf, cpu, 0, 2, 1, 24, 0, 0, 0x32, 24, platform, 0, 0, 0]
        return Data(words.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * UInt32($0))) } })
    }
}

final class XphoneCoreTests: XCTestCase {
    private var root: URL!
    private let layout = SDKLayout(sdk: nil, sdkVersion: "26.0", swiftResources: URL(fileURLWithPath: "/swift"))

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("xphone-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func write(_ path: String, _ text: String = "") throws {
        let url = root.appendingPathComponent("My App/" + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private var folder: URL { root.appendingPathComponent("My App") }
    private func assertThrows(_ expected: BuildError, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body()) { XCTAssertEqual($0 as? BuildError, expected) }
    }

    func testReadsProject() throws {
        try write("App.swift", "@main struct A {}")
        try write("Views/Home.swift")
        try write("Package.swift")
        try write("MyAppTests/T.swift")
        try write("Assets.xcassets/icon.png")
        try write("Images/cat.png")
        try write("en.lproj/Localizable.strings")
        let project = try Project.read(folder)
        XCTAssertEqual(project.moduleName, "My_App")
        XCTAssertEqual(project.bundleIdentifier, "com.xphone.My-App")
        XCTAssertEqual(project.swiftFiles.map(\.lastPathComponent), ["App.swift", "Home.swift"])
        XCTAssertEqual(project.resources.map(\.path), ["cat.png", "en.lproj/Localizable.strings"])
        XCTAssertEqual(project.warnings.count, 1)
    }

    func testRejectsProjectsItCannotBuild() throws {
        try write("a.txt")
        assertThrows(.noSwiftFiles) { _ = try Project.read(folder) }
        try write("A.swift", "// uses @main\nstruct A {}")
        assertThrows(.noEntryPoint) { _ = try Project.read(folder) }
        try write("main.swift")
        XCTAssertNoThrow(try Project.read(folder))
        try write("Lib/x.m")
        assertThrows(.unsupportedFiles(["Lib/x.m"])) { _ = try Project.read(folder) }
    }

    func testBuildsAnIPAThatUnzips() throws {
        try write("main.swift")
        try write("data.json", "{}")
        try write("Info.plist", """
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>Wrong</string>
        <key>CFBundleVersion</key><string>$(VERSION)</string>
        <key>NSCameraUsageDescription</key><string>Scan</string></dict></plist>
        """)
        let compiler = FakeCompiler()
        let output = try Builder(compiler: compiler, layout: layout)
            .build(Project.read(folder), in: root.appendingPathComponent("work"))
        XCTAssertFalse(compiler.swiftArguments.contains("-parse-as-library"))
        XCTAssertTrue(compiler.linkArguments.contains("-no_adhoc_codesign"))

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", output.ipa.path, "-d", root.appendingPathComponent("x").path]
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        let app = root.appendingPathComponent("x/Payload/My_App.app")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("My_App").path))
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("data.json").path))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "My_App")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "1")
        XCTAssertEqual(plist["NSCameraUsageDescription"] as? String, "Scan")
    }

    func testFailedBuildLeavesNoIPA() throws {
        try write("App.swift", "@main struct A {}")
        let work = root.appendingPathComponent("work"), compiler = FakeCompiler()
        let builder = Builder(compiler: compiler, layout: layout), project = try Project.read(folder)
        let ipa = try builder.build(project, in: work).ipa
        XCTAssertTrue(compiler.swiftArguments.contains("-parse-as-library"))

        compiler.swiftResult = ToolResult(exitCode: 1, log: "/p/App.swift:3:7: error: cannot find 'x' in scope\n")
        XCTAssertThrowsError(try builder.build(project, in: work)) {
            XCTAssertEqual("\($0)", "App.swift:3:7: error: cannot find 'x' in scope")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ipa.path))
    }

    func testRejectsExecutablesForOtherSystems() throws {
        try write("main.swift")
        let compiler = FakeCompiler()
        for wrong in [FakeCompiler.machO(platform: 1), FakeCompiler.machO(platform: 2, cpu: 0x0100_0007), Data([1, 2])] {
            compiler.executable = wrong
            XCTAssertThrowsError(try Builder(compiler: compiler, layout: layout)
                .build(Project.read(folder), in: root.appendingPathComponent("work")))
        }
    }

    func testChecksum() { XCTAssertEqual(Zip.crc32(Data("123456789".utf8)), 0xcbf4_3926) }
}
