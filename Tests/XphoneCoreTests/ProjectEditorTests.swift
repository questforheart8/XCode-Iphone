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

    func testStaysInTheOpenFolder() throws {
        let file = "Cat.xcodeproj/project.pbxproj"
        func out(_ path: String, _ text: String) throws { try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8) }
        try out("Other.swift", "@main struct B {}")
        try out("Other.plist", "<plist><dict><key>CFBundleVersion</key><string>7</string></dict></plist>")
        try write("Code/More.swift")
        let changed = old.replacingOccurrences(of: "\t\tAA04 =", with: """
        \t\tBB01 = {isa = PBXBuildFile; fileRef = BB02; };
        \t\tBB02 = {isa = PBXFileReference; path = ../Other.swift; sourceTree = SOURCE_ROOT; };
        \t\tBB03 = {isa = PBXBuildFile; fileRef = BB04; };
        \t\tBB04 = {isa = PBXFileReference; path = Code/../Code/More.swift; sourceTree = SOURCE_ROOT; };
        \t\tAA04 =
        """).replacingOccurrences(of: "/* App.swift in Sources */,", with: "/* App.swift in Sources */, BB01, BB03,")
            .replacingOccurrences(of: "SDKROOT = iphoneos;", with: "SDKROOT = iphoneos; INFOPLIST_FILE = ../Other.plist; SWIFT_OBJC_BRIDGING_HEADER = \"$(SRCROOT)/../x.h\"; CODE_SIGN_ENTITLEMENTS = ../e.plist;")
        try write(file, changed)
        let project = try Project.read(folder)
        XCTAssertEqual(project.swiftFiles.map(\.lastPathComponent), ["App.swift", "More.swift"])
        XCTAssertNil(project.infoPlist)
        XCTAssertNil(project.bridgingHeader)
        XCTAssertEqual(project.warnings.filter { $0.contains("outside the project's folder") }.count, 3)
        // Settings aren't written there either.
        var editor = try XCTUnwrap(ProjectEditor(folder))
        try editor.set(["CURRENT_PROJECT_VERSION": "9"])
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent("Other.plist"), encoding: .utf8).contains(">7<"))
        // A project one level down may use its neighbours.
        try FileManager.default.moveItem(at: folder, to: root.appendingPathComponent("Inner"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root.appendingPathComponent("Inner"), to: folder.appendingPathComponent("Inner"))
        try FileManager.default.moveItem(at: root.appendingPathComponent("Other.swift"), to: folder.appendingPathComponent("Other.swift"))
        XCTAssertTrue(try Project.read(folder).swiftFiles.contains { $0.lastPathComponent == "Other.swift" })
    }

    func testDebugAndCapabilities() throws {
        try write("Cat.xcodeproj/project.pbxproj", old
            .replacingOccurrences(of: "MARKETING_VERSION = 1.0;", with: "MARKETING_VERSION = 1.0; SWIFT_ACTIVE_COMPILATION_CONDITIONS = \"DEBUG LOCAL\";")
            .replacingOccurrences(of: "SDKROOT = iphoneos;", with: "SDKROOT = iphoneos; CODE_SIGN_ENTITLEMENTS = Cat.entitlements;"))
        try write("Cat.entitlements", "<plist version=\"1.0\"><dict><key>com.apple.security.application-groups</key><array/><key>aps-environment</key><string>x</string></dict></plist>")
        let release = try Project.read(folder), debug = try Project.read(folder, debug: true)
        XCTAssertEqual([release.version, debug.version], ["1.0; }", "1.0"])
        XCTAssertFalse(release.swiftFlags.contains("DEBUG"))
        XCTAssertTrue(debug.swiftFlags.contains("LOCAL") && debug.swiftFlags.contains("DEBUG"))
        XCTAssertEqual(release.warnings, ["Capabilities must be added by your installer when it signs the app: application-groups, aps-environment."])
        let compiler = FakeCompiler()
        _ = try Builder(compiler: compiler, layout: layout).build(debug, in: root.appendingPathComponent("work"))
        XCTAssertTrue(compiler.swiftCalls[0].contains("-assert-config"))
    }

    /// Settings as in Xcode's own new projects, which name the level above.
    func testInheritedSettings() throws {
        try write("Cat.xcodeproj/project.pbxproj", old.replacingOccurrences(of: "MARKETING_VERSION = 1.0;", with: """
            MARKETING_VERSION = 1.0; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)"; OTHER_LDFLAGS = ("$(inherited)", "-lz", "-framework", MapKit, "-ObjC"); \
            SWIFT_ENABLE_BARE_SLASH_REGEX = YES; SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES; SWIFT_UPCOMING_FEATURE_EXISTENTIAL_ANY = NO;
            """))
        let project = try Project.read(folder, debug: true)
        XCTAssertTrue(project.swiftFlags.contains("DEBUG"))
        XCTAssertTrue(project.swiftFlags.contains("BareSlashRegexLiterals") && project.swiftFlags.contains("MemberImportVisibility"))
        XCTAssertFalse(project.swiftFlags.contains("ExistentialAny"))
        XCTAssertEqual(project.frameworks.suffix(2), ["-lz", "MapKit"])
        let compiler = FakeCompiler()
        _ = try Builder(compiler: compiler, layout: layout).build(project, in: root.appendingPathComponent("work"))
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

    /// Fixed values in an app's own Info.plist count, until the person changes them in Xphone.
    func testInfoPlistValues() throws {
        try write("Cat.xcodeproj/project.pbxproj", old.replacingOccurrences(of: "SDKROOT =", with: "INFOPLIST_FILE = Own.plist; SDKROOT ="))
        try write("Own.plist", "<plist version=\"1.0\"><dict><key>CFBundleShortVersionString</key>\n<string>4.2</string>"
            + "<key>CFBundleVersion</key><string>$(CURRENT_PROJECT_VERSION)</string><key>CFBundleDisplayName</key><string>The Cat</string></dict></plist>")
        var project = try Project.read(folder)
        XCTAssertEqual([project.version, project.buildNumber, project.displayName], ["4.2", "1", "The Cat"])
        var editor = try XCTUnwrap(ProjectEditor(folder))
        try editor.set(["MARKETING_VERSION": "5"])
        project = try Project.read(folder)
        XCTAssertEqual([project.version, project.displayName], ["5", "The Cat"])
        XCTAssertTrue(text("Own.plist")!.contains("<string>$(MARKETING_VERSION)</string>"))
    }

    func testChoosingAnApp() throws {
        try write("Dogs/Dog.xcodeproj/project.pbxproj", old.replacingOccurrences(of: "name = Cat;", with: "name = Dog;"))
        try write("Dogs/Code/App.swift", "@main struct A {}")
        try write("Macs/Mac.xcodeproj/project.pbxproj", old.replacingOccurrences(of: "iphoneos", with: "macosx"))
        let apps = try Project.apps(in: folder)
        XCTAssertEqual(apps, [.init(file: "Cat.xcodeproj", name: "Cat"), .init(file: "Dogs/Dog.xcodeproj", name: "Dog")])
        XCTAssertEqual(try Project.read(folder).name, "Cat")
        try Project.choose(apps[1], in: folder)
        XCTAssertEqual(try Project.read(folder).name, "Dog")
        var editor = try XCTUnwrap(ProjectEditor(folder))
        try editor.set(["MARKETING_VERSION": "3"])
        XCTAssertEqual(try Project.read(folder).version, "3")
        XCTAssertFalse(text("Cat.xcodeproj/project.pbxproj")!.contains("= 3;"))
        // A choice that is gone doesn't stop the build.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Dogs"))
        XCTAssertEqual(try Project.read(folder).name, "Cat")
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
