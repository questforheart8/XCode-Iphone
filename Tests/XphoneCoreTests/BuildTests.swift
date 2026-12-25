import Foundation
import XCTest
@testable import XphoneCore

final class BuildTests: FolderTestCase {
    private func build(_ project: Project, _ compiler: FakeCompiler = FakeCompiler()) throws -> (Builder.Output, URL) {
        let output = try Builder(compiler: compiler, layout: layout).build(project, in: root.appendingPathComponent("work"))
        let app = try Unzip.unpack(output.ipa, to: root.appendingPathComponent("unzipped-\(UUID().uuidString)"))
        return (output, app.appendingPathComponent("\(project.moduleName).app"))
    }
    private func plist(_ app: URL) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as? [String: Any])
    }

    func testReadsPlainFolder() throws {
        try write("App.swift", "@main struct A {}")
        try write("Views/Home.swift")
        try write("Package.swift")
        try write("MyAppTests/T.swift")
        try write("Main.storyboard")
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
        assertThrows(BuildError.noSourceFiles) { _ = try Project.read(folder) }
        try write("A.swift", "// uses @main\nstruct A {}")
        assertThrows(BuildError.noEntryPoint) { _ = try Project.read(folder) }
        try write("main.swift")
        XCTAssertNoThrow(try Project.read(folder))
    }

    func testNewProjectsBuild() throws {
        for template in ProjectTemplate.allCases {
            let made = try template.create(named: "Cat \(template)", bundleIdentifier: "com.me.cat", in: root)
            let project = try Project.read(made)
            XCTAssertEqual(project.bundleIdentifier, "com.me.cat")
            XCTAssertEqual(project.warnings, [])
            let info = try plist(build(project).1)
            XCTAssertEqual(info["CFBundleIdentifier"] as? String, "com.me.cat")
            XCTAssertNotNil(info["UILaunchScreen"])
            XCTAssertThrowsError(try template.create(named: "Cat \(template)", bundleIdentifier: "a.b", in: root))
        }
    }

    func testIPAContents() throws {
        try write("main.swift")
        try write("data.json", "{}")
        try write("Info.plist", """
        <plist version="1.0"><dict><key>CFBundleExecutable</key><string>Wrong</string>
        <key>CFBundleVersion</key><string>$(VERSION)</string><key>UIMainStoryboardFile</key><string>Main</string>
        <key>NSCameraUsageDescription</key><string>$(PRODUCT_NAME) scans</string></dict></plist>
        """)
        let compiler = FakeCompiler()
        let (output, app) = try build(Project.read(folder), compiler)
        XCTAssertFalse(compiler.swiftCalls[0].contains("-parse-as-library"))
        XCTAssertTrue(compiler.linkCalls[0].contains("-no_adhoc_codesign"))
        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("data.json"), encoding: .utf8), "{}")
        let info = try plist(app)
        XCTAssertEqual(info["CFBundleExecutable"] as? String, "My_App")
        XCTAssertEqual(info["CFBundleVersion"] as? String, "1")
        XCTAssertEqual(info["NSCameraUsageDescription"] as? String, "My App scans")
        XCTAssertNil(info["UIMainStoryboardFile"])

        // The system's own unzip must accept the file and see the executable as one.
        let unzip = Process(), plain = root.appendingPathComponent("system")
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", output.ipa.path, "-d", plain.path]
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: plain.appendingPathComponent("Payload/My_App.app/My_App").path))
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: plain.appendingPathComponent("Payload/My_App.app/data.json").path))
    }

    func testFailedBuildLeavesNoIPA() throws {
        try write("App.swift", "@main struct A {}")
        let compiler = FakeCompiler(), project = try Project.read(folder)
        let ipa = try build(project, compiler).0.ipa
        XCTAssertTrue(compiler.swiftCalls[0].contains("-parse-as-library"))
        compiler.swiftResult = ToolResult(exitCode: 1, log: "/p/App.swift:3:7: error: cannot find 'x' in scope\n")
        XCTAssertThrowsError(try build(project, compiler)) { XCTAssertEqual("\($0)", "App.swift:3:7: error: cannot find 'x' in scope") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ipa.path))
    }

    func testMessagesNameTheOriginalFile() throws {
        try write("App.swift", "@main struct A {}\n#Preview { A() }\nlet x = 1\n")
        let compiler = FakeCompiler()
        compiler.swiftResult = ToolResult(exitCode: 1, log: root.path + "/work/Sources/My_App/0/App.swift:3:5: error: bad\n")
        XCTAssertThrowsError(try build(Project.read(folder), compiler)) {
            guard case BuildError.compileFailed(let list, _) = $0 else { return XCTFail() }
            XCTAssertEqual(list[0].file, folder.appendingPathComponent("App.swift").path)
        }
        XCTAssertEqual(compiler.swiftTexts["App.swift"], "@main struct A {}\n                \nlet x = 1\n")
    }

    func testPreviewsInTextStay() {
        let text = "let a = \"#Preview { }\" // #Preview { }\n#Preview(\"x\", traits: .landscape) {\n  Text(\"}\")\n}\nlet b = 2"
        XCTAssertEqual(PreviewRemover.clean(text).split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) },
                       ["let a = \"#Preview { }\" // #Preview { }", "", "", "", "let b = 2"])
    }

    func testRejectsExecutablesForOtherSystems() throws {
        try write("main.swift")
        let compiler = FakeCompiler()
        for wrong in [FakeCompiler.machO(platform: 1), FakeCompiler.machO(platform: 2, cpu: 0x0100_0007), Data([1, 2])] {
            compiler.executable = wrong
            XCTAssertThrowsError(try build(Project.read(folder), compiler))
        }
    }

    func testNativeCodeAndLogKeeping() throws {
        try write("main.swift")
        try write("Code/a.m")
        try write("Code/a.h")
        try write("b.cpp")
        var project = try Project.read(folder)
        project.keepsLog = true
        let compiler = FakeCompiler()
        let info = try plist(build(project, compiler).1)
        XCTAssertEqual(compiler.clangCalls.compactMap(\.last).map { ($0 as NSString).lastPathComponent }.sorted(), ["XphoneLog.c", "XphoneVersion.c", "a.m", "b.cpp"])
        XCTAssertTrue(compiler.clangCalls[0].contains(folder.path + "/Code"))
        XCTAssertTrue(compiler.linkCalls[0].contains("-lc++"))
        XCTAssertEqual(info["UIFileSharingEnabled"] as? Bool, true)
    }

    func testAssets() throws {
        try write("main.swift", "let a = Color(.brandBlue); let b = Image(.catPhoto)")
        try write("Assets.xcassets/Cat Photo.imageset/c2.png", "2")
        try write("Assets.xcassets/Cat Photo.imageset/Contents.json",
                  #"{"images":[{"idiom":"universal","scale":"1x"},{"idiom":"universal","scale":"2x","filename":"c2.png"}]}"#)
        try write("Assets.xcassets/brand-blue.colorset/Contents.json", """
        {"colors":[{"idiom":"universal","color":{"color-space":"srgb","components":{"red":"0xFF","green":"0.500","blue":"0","alpha":"1.000"}}},
        {"idiom":"universal","appearances":[{"appearance":"luminosity","value":"dark"}],"color":{"color-space":"srgb","components":{"white":"1.0","alpha":"0.5"}}}]}
        """)
        try write("Assets.xcassets/AppIcon.appiconset/big.png", "icon")
        try write("Assets.xcassets/AppIcon.appiconset/Contents.json", #"{"images":[{"idiom":"universal","size":"1024x1024","filename":"big.png"}]}"#)
        let project = try Project.read(folder), compiler = FakeCompiler()
        XCTAssertEqual(project.warnings, [])
        XCTAssertEqual(project.colors["brand-blue"], .init(light: .init(red: 1, green: 0.5, blue: 0, alpha: 1), dark: .init(red: 1, green: 1, blue: 1, alpha: 0.5)))
        let app = try build(project, compiler).1
        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("Cat Photo@2x.png"), encoding: .utf8), "2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("AppIcon60x60@2x.png").path))
        XCTAssertNotNil(try plist(app)["CFBundleIcons"])
        let code = try XCTUnwrap(compiler.swiftTexts["XphoneAssets.swift"])
        XCTAssertTrue(code.contains(#"static let catPhoto = ImageResource(name: "Cat Photo", bundle: .main)"#))
        XCTAssertTrue(code.contains("static var brandBlue: UIColor"))
        XCTAssertEqual(AssetSymbols.symbols("URLIcon", dropping: "Image"), ["urlIcon"])
    }

    func testDarkPicturesDrawingsAndAccent() throws {
        try write("main.swift", "let b = Image(.photo)")
        func picture(_ name: String, _ files: [(String, dark: Bool)]) throws {
            for file in files { try write("A.xcassets/\(name).imageset/\(file.0)", file.0) }
            let items = files.map { #"{"idiom":"universal","filename":"\#($0.0)"\#($0.dark ? #","appearances":[{"appearance":"luminosity","value":"dark"}]"# : "")}"# }
            try write("A.xcassets/\(name).imageset/Contents.json", "{\"images\":[\(items.joined(separator: ","))]}")
        }
        try picture("photo", [("a.png", false), ("b.png", true)])
        try picture("logo", [("a.pdf", false)])
        try picture("shot", [("a.heic", false)])
        try picture("draw", [("a.svg", false)])
        try write("A.xcassets/AccentColor.colorset/Contents.json",
                  #"{"colors":[{"idiom":"universal","color":{"color-space":"srgb","components":{"red":"1","green":"0","blue":"0","alpha":"1"}}}]}"#)
        let project = try Project.read(folder), compiler = FakeCompiler()
        XCTAssertEqual(project.darkImages, ["photo"])
        XCTAssertEqual(project.warnings.count, 1)
        XCTAssertTrue(project.warnings[0].contains("draw.imageset"))
        let work = root.appendingPathComponent("work")
        let output = try Builder(compiler: compiler, layout: layout, draw: { Data("\($0.lastPathComponent) \($1 ?? 0)".utf8) }).build(project, in: work)
        let app = try Unzip.unpack(output.ipa, to: root.appendingPathComponent("out")).appendingPathComponent("My_App.app")
        for (name, content) in ["photo.png": "a.png", "photo-xphone-dark.png": "b.png", "logo@2x.png": "a.pdf 2", "logo@3x.png": "a.pdf 3", "shot.png": "a.heic 0"] {
            XCTAssertEqual(try? String(contentsOf: app.appendingPathComponent(name), encoding: .utf8), content, name)
        }
        XCTAssertEqual(compiler.clangCalls.compactMap(\.last).map { ($0 as NSString).lastPathComponent }, ["XphoneVersion.c", "XphoneSupport.c"])
        let code = try XCTUnwrap(compiler.swiftTexts["XphoneAssets.swift"])
        for part in [#"let special: Set<String> = ["photo"]"#, #"case ImageResource(name: "photo", bundle: .main): self.init("photo""#, "static var accentColor: Color"] { XCTAssertTrue(code.contains(part), part) }
        XCTAssertThrowsError(try Builder(compiler: compiler, layout: layout, draw: { _, _ in nil }).build(project, in: work))
    }

    func testStringCatalog() throws {
        try write("main.swift")
        try write("Localizable.xcstrings", #"{"sourceLanguage":"en","version":"1.0","strings":{"Hi":{"localizations":{"de":{"stringUnit":{"state":"translated","value":"Hallo"}}}}}}"#)
        let app = try build(Project.read(folder)).1
        let table = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("de.lproj/Localizable.strings")), format: nil)
        XCTAssertEqual(table as? [String: String], ["Hi": "Hallo"])
    }

    func testNamesFromFilesStayInTheApp() throws {
        try write("main.swift")
        try write("L.xcstrings", #"{"strings":{"Hi":{"localizations":{"../../de":{"stringUnit":{"value":"a"}},"fr":{"stringUnit":{"value":"b"}}}}}}"#)
        try write("A.xcassets/Cat.imageset/Contents.json", #"{"images":[{"filename":"cat.png","scale":"/../../2x"},{"filename":"../../main.swift","scale":"1x"}]}"#)
        try write("A.xcassets/Cat.imageset/cat.png", "x")
        try write("movie.mp4", "version https://git-lfs.github.com/spec/v1\noid sha256:4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393\nsize 12345\n")
        try "secret".write(to: root.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.txt"), withDestinationURL: root.appendingPathComponent("other.txt"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("near.txt"), withDestinationURL: folder.appendingPathComponent("main.swift"))
        let project = try Project.read(folder)
        XCTAssertEqual(Array(project.generated.keys), ["fr.lproj/L.strings"])
        XCTAssertEqual(project.resources.map(\.path), ["near.txt"])
        XCTAssertTrue(project.warnings.contains { $0.contains("Git LFS") })
        XCTAssertTrue(project.warnings.contains(XcodeProject.outside("link.txt")))
        _ = try build(project)
        // Whatever a name says, nothing is written outside the app.
        var bad = project
        bad.generated["../../../x"] = Data()
        XCTAssertThrowsError(try build(bad))
    }

    func testPluralForms() throws {
        let catalog = #"""
        {"sourceLanguage":"en","strings":{
        "%lld cats":{"localizations":{"en":{"variations":{"plural":{"one":{"stringUnit":{"value":"%lld cat"}},"other":{"stringUnit":{"value":"%lld cats"}}}}}}},
        "%@ has %lld":{"localizations":{"en":{"variations":{"plural":{"other":{"stringUnit":{"value":"%1$@ has %2$lld"}}}}}}},
        "Mix":{"localizations":{"en":{"stringUnit":{"value":"%#@a@ left"},"substitutions":{"a":{"argNum":1,"formatSpecifier":"lld","variations":{"plural":{"other":{"stringUnit":{"value":"%arg cats"}}}}}}}}},
        "Tap":{"localizations":{"en":{"variations":{"device":{"mac":{"stringUnit":{"value":"Click"}},"other":{"stringUnit":{"value":"Touch"}}}}}}}}}
        """#
        let files = try StringCatalog.files(Data(catalog.utf8), table: "L")
        func read(_ name: String) throws -> [String: Any] {
            try XCTUnwrap(PropertyListSerialization.propertyList(from: XCTUnwrap(files[name]), format: nil) as? [String: Any])
        }
        XCTAssertEqual(try read("en.lproj/L.strings") as? [String: String], ["Tap": "Touch"])
        let forms = try read("en.lproj/L.stringsdict")
        func rule(_ key: String, _ name: String) -> [String: String]? { (forms[key] as? [String: Any])?[name] as? [String: String] }
        func format(_ key: String) -> String? { (forms[key] as? [String: Any])?["NSStringLocalizedFormatKey"] as? String }
        XCTAssertEqual(rule("%lld cats", "value"), ["one": "%lld cat", "other": "%lld cats", "NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld"])
        XCTAssertEqual([format("%lld cats"), format("%@ has %lld"), format("Mix")], ["%#@value@", "%2$#@value@", "%1$#@a@ left"])
        XCTAssertEqual(rule("Mix", "a")?["other"], "%1$lld cats")
        XCTAssertEqual(StringCatalog.specifiers("100%% of %2$@ and %1$.2f"), [".2f", "@"].map { $0.replacingOccurrences(of: ".2", with: "") })
    }

    func testDataModel() throws {
        try write("M.xcdatamodeld/M.xcdatamodel/contents", """
        <?xml version="1.0"?><model type="com.apple.IDECoreDataModeler.DataModel">
        <entity name="Item" representedClassName="Item" syncable="YES" codeGenerationType="class">
        <attribute name="title" optional="YES" attributeType="String"/><attribute name="count" attributeType="Integer 32" usesScalarValueType="YES"/>
        <relationship name="tags" toMany="YES" deletionRule="Cascade" destinationEntity="Tag" inverseName="item" inverseEntity="Tag"/></entity>
        <entity name="Tag" representedClassName="Tag" codeGenerationType="class"><relationship name="item" maxCount="1" destinationEntity="Item"/></entity></model>
        """)
        let model = try DataModel(folder.appendingPathComponent("M.xcdatamodeld"))
        XCTAssertEqual(model.versions[0].entities[0].relationships[0].deletion, "Cascade")
        let code = try XCTUnwrap(model.swiftSource())
        for line in ["public class Item: NSManagedObject {}", "public var title: String?", "public var count: Int32", "public var tags: NSSet?",
                     "public var item: Item?", "func addToTags(_ value: Tag)"] { XCTAssertTrue(code.contains(line), line) }
    }

    func testPackagesFrameworksAndExtensions() throws {
        let project = try Project.read(root.appendingPathComponent(copyBig()))
        XCTAssertEqual(project.libraries.map(\.name), ["CPart", "Maths", "Kit"])
        XCTAssertEqual(project.extensions.map(\.name), ["Widget"])
        let compiler = FakeCompiler(), app = try build(project, compiler).1
        XCTAssertEqual(compiler.swiftCalls.count, 4)
        XCTAssertEqual(try plist(app.appendingPathComponent("PlugIns/Widget.appex"))["CFBundlePackageType"] as? String, "XPC!")
        XCTAssertTrue(compiler.linkCalls[1].contains("_NSExtensionMain"))
    }
    /// The project in `Examples/Everything`.
    private func copyBig() throws -> String {
        let source = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../Examples/Everything").standardized
        try FileManager.default.copyItem(at: source, to: root.appendingPathComponent("Everything"))
        return "Everything"
    }

    func testPackageVersions() throws {
        let tags = ["1.0.0", "v1.4.2", "1.10.0", "2.0.0-beta.1", "2.0.0", "nightly"]
        XCTAssertEqual(PackageReference.Requirement.upToNextMajor("1.2.0").newest(of: tags), "1.10.0")
        XCTAssertEqual(PackageReference.Requirement.upToNextMinor("1.4.0").newest(of: tags), "v1.4.2")
        XCTAssertEqual(PackageReference.Requirement.exact("2.0.0").newest(of: tags), "2.0.0")
        XCTAssertNil(PackageReference.Requirement.upToNextMajor("3.0.0").newest(of: tags))
        XCTAssertThrowsError(try PackageManifest("import PackageDescription\nlet package = Package(name: \"A\", targets: make())", folder: folder))
    }

    func testChecksums() {
        XCTAssertEqual(Zip.crc32(Data("123456789".utf8)), 0xcbf4_3926)
        XCTAssertEqual(SHA1.hex(Data("abc".utf8)), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(SHA1.hex(Data(repeating: 97, count: 200)), "e61cfffe0d9195a525fc6cf06ca2d77119c24a40")
        XCTAssertEqual(GitHubSync.blobName(Data("hello\n".utf8)), "ce013625030ba8dba906f756967f9e9ca394464a")
    }
}
