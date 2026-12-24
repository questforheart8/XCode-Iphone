import XCTest
@testable import XphoneCore

final class ProjectEditorTests: FolderTestCase {
    /// The older kind of project file, which lists every file.
    private let old = """
    // !$*UTF8*$!
    {
    \tobjects = {
    \t\tAA01 /* App.swift in Sources */ = {isa = PBXBuildFile; fileRef = AA02 /* App.swift */; };
    \t\tAA02 /* App.swift */ = {isa = PBXFileReference; path = App.swift; sourceTree = "<group>"; };
    \t\tAA03 = {isa = PBXGroup; children = (
    \t\t\tAA02 /* App.swift */,
    \t\t); path = Code; sourceTree = "<group>"; };
    \t\tAA04 = {isa = PBXGroup; children = (AA03, ); sourceTree = "<group>"; };
    \t\tAA05 = {isa = PBXSourcesBuildPhase; files = (
    \t\t\tAA01 /* App.swift in Sources */,
    \t\t); };
    \t\tAA06 = {isa = PBXNativeTarget; name = Cat; productType = "com.apple.product-type.application"; buildPhases = (AA05, ); buildConfigurationList = AA07; };
    \t\tAA07 = {isa = XCConfigurationList; buildConfigurations = (AA08 /* Debug */, AA09 /* Release */, ); };
    \t\tAA08 /* Debug */ = {isa = XCBuildConfiguration; name = Debug; buildSettings = {
    \t\t\t\tMARKETING_VERSION = 1.0;
    \t\t\t}; };
    \t\tAA09 /* Release */ = {isa = XCBuildConfiguration; name = Release; buildSettings = {
    \t\t\t\tMARKETING_VERSION = "1.0; }";
    \t\t\t\tSDKROOT = iphoneos;
    \t\t\t}; };
    \t\tAA10 = {isa = PBXProject; mainGroup = AA04; targets = (AA06, ); };
    \t};
    \trootObject = AA10;
    }
    """

    override func setUpWithError() throws {
        try super.setUpWithError()
        try write("Cat.xcodeproj/project.pbxproj", old)
        try write("Code/App.swift", "@main struct A {}")
    }

    func testSettings() throws {
        var editor = try XCTUnwrap(ProjectEditor(folder))
        try editor.set(["MARKETING_VERSION": "2.5", "INFOPLIST_KEY_CFBundleDisplayName": "My \"Cat\"", "PRODUCT_BUNDLE_IDENTIFIER": "com.me.cat"])
        let project = try Project.read(folder)
        XCTAssertEqual(project.version, "2.5")
        XCTAssertEqual(project.displayName, "My \"Cat\"")
        XCTAssertEqual(project.bundleIdentifier, "com.me.cat")
        XCTAssertEqual(text("Cat.xcodeproj/project.pbxproj")?.components(separatedBy: "MARKETING_VERSION = 2.5;").count, 3)
        XCTAssertTrue(text("Cat.xcodeproj/project.pbxproj")!.contains("SDKROOT = iphoneos;"))
    }

    func testSettingsFiles() throws {
        try write("Code/Base.xcconfig", "MARKETING_VERSION = 9 // not used\nPRODUCT_BUNDLE_IDENTIFIER = com.me.$(TARGET_NAME)\nIPHONEOS_DEPLOYMENT_TARGET[sdk=x] = 1")
        try write("Code/App.xcconfig", "#include \"Base.xcconfig\"\nCURRENT_PROJECT_VERSION = 7")
        try write("Cat.xcodeproj/project.pbxproj", old
            .replacingOccurrences(of: "name = Release;", with: "name = Release; baseConfigurationReference = AA20;")
            .replacingOccurrences(of: "\t\t); path = Code;", with: "\t\tAA20, ); path = Code;")
            .replacingOccurrences(of: "\t\tAA10 =", with: "\t\tAA20 = {isa = PBXFileReference; path = App.xcconfig; sourceTree = \"<group>\"; };\n\t\tAA10 ="))
        let project = try Project.read(folder)
        XCTAssertEqual(project.bundleIdentifier, "com.me.Cat")
        XCTAssertEqual(project.buildNumber, "7")
        XCTAssertEqual(project.version, "1.0; }")
    }

    func testFiles() throws {
        var editor = try XCTUnwrap(ProjectEditor(folder))
        for path in ["Code/New File.swift", "data.json", "notes.md"] {
            try write(path, "1")
            try editor.add(folder.appendingPathComponent(path))
        }
        var project = try Project.read(folder)
        XCTAssertEqual(project.swiftFiles.map(\.lastPathComponent).sorted(), ["App.swift", "New File.swift"])
        XCTAssertEqual(project.resources.map(\.path), ["data.json"])

        try FileManager.default.removeItem(at: folder.appendingPathComponent("Code/New File.swift"))
        try editor.remove(folder.appendingPathComponent("Code/New File.swift"))
        project = try Project.read(folder)
        XCTAssertEqual(project.swiftFiles.map(\.lastPathComponent), ["App.swift"])
        XCTAssertEqual(project.warnings, [])
    }

    func testSyncedFoldersNeedNoChange() throws {
        let made = try ProjectTemplate.swiftUI.create(named: "New", bundleIdentifier: "a.b", in: root)
        let file = made.appendingPathComponent("New/Extra.swift"), before = try Data(contentsOf: made.appendingPathComponent("New.xcodeproj/project.pbxproj"))
        try Data().write(to: file)
        var editor = try XCTUnwrap(ProjectEditor(made))
        try editor.add(file)
        XCTAssertEqual(try Data(contentsOf: made.appendingPathComponent("New.xcodeproj/project.pbxproj")), before)
        try ProjectEditor.setIcon(Data("png".utf8), in: made)
        XCTAssertNotNil(try Project.read(made).icon)
        try editor.set(["CURRENT_PROJECT_VERSION": "7"])
        XCTAssertEqual(try Project.read(made).buildNumber, "7")
    }
}
