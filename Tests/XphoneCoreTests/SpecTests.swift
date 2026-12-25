import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import XphoneCore

final class SpecTests: FolderTestCase {
    func testYaml() throws {
        let yaml = try Yaml.parse(#"""
        # A comment
        ---
        name: My App # after a value
        url: https://a.b/#c
        "quoted key": 'it''s'
        escaped: "a \"b\"\n: c"
        base: &base {a: 1, b: [x, "y, z"]}
        list:
        - one
        - key: two
          more:
            - deep
        -   - inner
        merged:
          <<: *base
          a: 2
        same: *base
        text: |
          first
            second

          third
        folded: >-
          one
          two
        long: [a,
          b]
        words: goes
          on
        empty:
        yes: yes
        number: 1.10
        """#)
        XCTAssertEqual(yaml["name"]?.text, "My App")
        XCTAssertEqual(yaml["url"]?.text, "https://a.b/#c")
        XCTAssertEqual(yaml["quoted key"]?.text, "it's")
        XCTAssertEqual(yaml["escaped"]?.text, "a \"b\"\n: c")
        XCTAssertEqual(yaml["list"]?.items.count, 3)
        XCTAssertEqual(yaml["list"]?.items[1]["more"]?.texts, ["deep"])
        XCTAssertEqual(yaml["list"]?.items[2].texts, ["inner"])
        XCTAssertEqual(yaml["merged"]?["a"]?.text, "2")
        XCTAssertEqual(yaml["merged"]?["b"]?.texts, ["x", "y, z"])
        XCTAssertEqual(yaml["same"], yaml["base"])
        XCTAssertEqual(yaml["text"]?.text, "first\n  second\n\nthird\n")
        XCTAssertEqual(yaml["folded"]?.text, "one two")
        XCTAssertEqual(yaml["long"]?.texts, ["a", "b"])
        XCTAssertEqual(yaml["words"]?.text, "goes on")
        XCTAssertEqual(yaml["empty"]?.text, "")
        XCTAssertEqual(yaml["yes"]?.flag, true)
        XCTAssertEqual(yaml["number"]?.text, "1.10")
        for wrong in ["a: 1\n   b: 2", "a: [1", "a: {b", "a: \"x", "a: *none", "a: 1\nb", "a: [}]", "\t- a: b\n -c", "a: {b c, d}"] {
            XCTAssertThrowsError(try Yaml.parse(wrong), wrong)
        }
    }

    private let spec = """
    name: Cats
    options:
      bundleIdPrefix: com.me
      deploymentTarget:
        iOS: 17.2
    settings:
      SWIFT_VERSION: 6.0
    settingGroups:
      shared:
        MARKETING_VERSION: 3.1
        ENABLED: YES
    packages:
      Log:
        url: https://github.com/a/swift-log
        from: 1.2.0
      Tools: {path: Packages/Tools}
    targetTemplates:
      Base:
        platform: iOS
        sources: ["${folder}"]
    targets:
      Cat_App:
        type: application
        templates: [Base]
        templateAttributes: {folder: App}
        sources:
          - path: Shared
            excludes: ["**/*.txt", Old]
          - path: Missing
            optional: true
        settings:
          groups: [shared]
          base: {CURRENT_PROJECT_VERSION: 8}
          configs:
            release: {SWIFT_ACTIVE_COMPILATION_CONDITIONS: SHIP}
            debug: {CURRENT_PROJECT_VERSION: 9}
        info:
          path: App/Info.plist
          properties:
            CFBundleDisplayName: Cat Pictures
            UILaunchScreen: {}
            UIBackgroundModes: [audio]
            Flag: true
        dependencies:
          - target: Widget
          - target: Kit
          - sdk: MapKit.framework
        preBuildScripts:
          - {name: Lint, script: swiftlint}
      Widget:
        type: app-extension
        platform: iOS
        sources: Widget
        info: {path: Widget/Info.plist, properties: {NSExtension: {NSExtensionPointIdentifier: com.apple.widgetkit-extension}}}
      Kit:
        type: framework
        platform: [iOS, macOS]
        sources: Kit
        platformSuffix: ""
      Mac:
        type: application
        platform: macOS
        sources: Mac
    """

    func testProjectFile() throws {
        try write("project.yml", spec)
        try write("App/Main.swift", "@main struct A {}")
        // Left over from a run of XcodeGen, which would write it again.
        try write("App/Info.plist", "<plist version=\"1.0\"><dict><key>CFBundleDisplayName</key><string>Old</string></dict></plist>")
        for path in ["Shared/a.swift", "Shared/b.txt", "Shared/In/c.txt", "Shared/In/d.json", "Shared/Old/e.swift", "Widget/w.swift", "Kit/k.swift", "Mac/m.swift"] { try write(path) }
        let project = try Project.read(folder)
        XCTAssertEqual(project.name, "Cat_App")
        XCTAssertEqual([project.bundleIdentifier, project.version, project.buildNumber], ["com.me.Cat-App", "3.1", "8"])
        XCTAssertEqual([project.displayName, project.deploymentTarget], ["Cat Pictures", "17.2"])
        XCTAssertEqual(project.swiftFiles.map(\.lastPathComponent), ["Main.swift", "a.swift"])
        XCTAssertEqual(project.resources.map(\.path), ["d.json"])
        XCTAssertEqual(project.frameworks, ["MapKit"])
        XCTAssertEqual(project.swiftFlags, ["-swift-version", "6", "-D", "SHIP"])
        XCTAssertEqual(project.libraries.map(\.name), ["Kit"])
        XCTAssertEqual(project.extensions.map(\.bundleIdentifier), ["com.me.Widget"])
        XCTAssertEqual(project.warnings, ["The build script \"Lint\" was skipped: iOS can't run scripts."])
        XCTAssertEqual(try Project.apps(in: folder).map(\.name), ["Cat_App"])
        XCTAssertNil(try ProjectEditor(folder))
        XCTAssertEqual(Project.settingsPlace(of: folder), .spec)

        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: InfoPlist.data(for: project, sdkVersion: "26.5"), format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "Cat Pictures")
        XCTAssertEqual(plist["UIBackgroundModes"] as? [String], ["audio"])
        XCTAssertEqual(plist["Flag"] as? Bool, true)
        let widget = try InfoPlist.own(project.extensions[0])["NSExtension"] as? [String: String]
        XCTAssertEqual(widget, ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"])
    }

    func testOtherSpecs() throws {
        try write("project.yml", "name: Not for XcodeGen")
        try write("main.swift")
        XCTAssertEqual(Project.settingsPlace(of: folder), .none)
        XCTAssertEqual(try Project.read(folder).name, "My App")
        try write("project.yml", "targets:\n  A: [")
        XCTAssertThrowsError(try Project.read(folder)) { XCTAssertTrue($0.localizedDescription.contains("project.yml"), $0.localizedDescription) }
        try write("shared.yml", "name: B\nsettings: {PRODUCT_BUNDLE_IDENTIFIER: a.b}")
        try write("project.yml", "include: shared.yml\ntargets:\n  A:\n    type: application\n    platform: iOS\n    sources: main.swift")
        XCTAssertEqual(try Project.read(folder).bundleIdentifier, "a.b")
        XCTAssertEqual(try Project.read(folder).swiftFiles.count, 1)
    }

    func testChangingSettings() throws {
        try write("main.swift")
        func change(_ spec: String, _ change: (inout AppSettings) -> Void) throws -> String? {
            try write("project.yml", spec)
            var settings = AppSettings(try Project.read(folder))
            change(&settings)
            try settings.save(in: folder)
            XCTAssertEqual(AppSettings(try Project.read(folder)), settings)
            return text("project.yml")
        }
        let head = "# My app\ntargets:\n  A: # the app\n    type: application\n    platform: iOS\n    sources: main.swift\n"
        XCTAssertEqual(try change(head + "    settings:\n      base:\n        MARKETING_VERSION: '1.0' # shown\n        PRODUCT_BUNDLE_IDENTIFIER: a.b\n    deploymentTarget: \"17.0\"\n") {
            ($0.version, $0.bundleIdentifier, $0.deploymentTarget, $0.buildNumber) = ("2.1", "c.d", "18.0", "7")
        }, head + "    settings:\n      base:\n        CURRENT_PROJECT_VERSION: \"7\"\n        MARKETING_VERSION: \"2.1\" # shown\n        PRODUCT_BUNDLE_IDENTIFIER: c.d\n    deploymentTarget: \"18.0\"\n")
        XCTAssertEqual(try change(head) { $0.displayName = "Cats & Dogs" },
                       head.replacingOccurrences(of: "# the app\n", with: "# the app\n    settings:\n      base:\n        INFOPLIST_KEY_CFBundleDisplayName: \"Cats & Dogs\"\n"))
        let info = head + "    info:\n      path: Info.plist\n      properties:\n        CFBundleShortVersionString: \"1.0\"\n        X: [a]\nsettings:\n  CURRENT_PROJECT_VERSION: 3\n"
        XCTAssertEqual(try change(info) { ($0.version, $0.buildNumber, $0.displayName) = ("1.1", "4", "Cat") },
                       info.replacingOccurrences(of: "\"1.0\"", with: "\"1.1\"").replacingOccurrences(of: ": 3", with: ": \"4\"")
                        .replacingOccurrences(of: "properties:\n", with: "properties:\n        CFBundleDisplayName: Cat\n"))
        // A short form that can't be changed line by line stays as it was.
        let short = "targets:\n  A: {type: application, platform: iOS, sources: main.swift}\n"
        XCTAssertThrowsError(try change(short) { $0.version = "9" })
        XCTAssertEqual(text("project.yml"), short)
    }

    // MARK: Locked versions

    func testLockedVersions() throws {
        let project = folder.appendingPathComponent("App.xcodeproj")
        try write("App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", """
        {"version": 3, "originHash": "x", "pins": [
        {"identity": "swift-log", "kind": "remoteSourceControl", "location": "https://github.com/Apple/swift-log.git", "state": {"revision": "aaaaaaaaaa", "version": "1.5.0"}},
        {"identity": "main", "location": "git@github.com:a/main.git", "state": {"revision": "bbbbbbbbbb", "branch": "main"}}]}
        """)
        try write("Package.resolved", """
        {"version": 1, "object": {"pins": [
        {"package": "Log", "repositoryURL": "https://github.com/apple/swift-log", "state": {"revision": "cccc", "version": "1.4.0", "branch": null}},
        {"package": "Old", "repositoryURL": "https://github.com/a/old", "state": {"revision": "dddd", "version": "0.1.0", "branch": null}}]}}
        """)
        let pins = PackagePins(for: project)
        XCTAssertEqual(pins.pin("https://github.com/apple/swift-log", .upToNextMajor("1.0.0"))?.revision, "aaaaaaaaaa")
        XCTAssertEqual(pins.pin("https://github.com/a/main", .branch("main"))?.name, "main")
        XCTAssertEqual(pins.pin("https://github.com/a/old", .exact("0.1.0"))?.revision, "dddd")
        // The project moved on, so the lock is out of date.
        XCTAssertNil(pins.pin("https://github.com/apple/swift-log", .upToNextMajor("2.0.0")))
        XCTAssertNil(pins.pin("https://github.com/a/main", .branch("next")))
        XCTAssertNil(pins.pin("https://github.com/other/swift-log", .upToNextMajor("1.0.0")))
    }

    func testDownloadsTheLockedVersion() async throws {
        try write("project.yml", "packages:\n  Log: {url: https://github.com/a/log, from: 1.0.0}\ntargets:\n  A: {type: application, platform: iOS, sources: main.swift, dependencies: [{package: Log}]}")
        try write("Package.resolved", #"{"version": 2, "pins": [{"identity": "log", "location": "https://github.com/a/log", "state": {"revision": "abc123", "version": "1.2.0"}}]}"#)
        let asked = Asked()
        let store = PackageStore(project: folder, http: { request in
            await asked.add(request.url!.path)
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!)
        })
        do { try await store.download(for: folder); XCTFail("nothing was thrown") } catch {}
        let paths = await asked.paths
        XCTAssertEqual(paths, ["/repos/a/log/zipball/abc123"])
    }
    func testLocksNewVersions() async throws {
        try write("project.yml", "packages:\n  Log: {url: https://github.com/a/log.git, from: 1.0.0}\n  Net: {url: https://github.com/a/net, branch: main}\ntargets:\n  A: {type: application, platform: iOS, sources: main.swift, dependencies: [{package: Log}]}")
        let source = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("let package = Package(name: \"Log\", targets: [])".utf8).write(to: source.appendingPathComponent("Package.swift"))
        let zip = root.appendingPathComponent("repo.zip")
        try Zip.pack(folder: source, as: "repo", executables: [], to: zip)
        let archive = try Data(contentsOf: zip), asked = Asked()
        let store = PackageStore(project: folder, http: { request in
            let path = request.url!.path
            await asked.add(path)
            let body = path.contains("zipball") ? archive : path.hasSuffix("tags")
                ? Data(#"[{"name": "2.0.0", "commit": {"sha": "two"}}, {"name": "v1.3", "commit": {"sha": "one"}}]"#.utf8) : Data(#"{"sha": "tip"}"#.utf8)
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        XCTAssertTrue(PackageStore.hasPackages(folder))
        try await store.download(for: folder)
        var paths = await asked.paths
        XCTAssertEqual(paths, ["/repos/a/log/tags", "/repos/a/log/zipball/one", "/repos/a/net/commits/main", "/repos/a/net/zipball/tip"])
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text("Package.resolved")).utf8)) as? [String: Any])
        let states = (file["pins"] as? [[String: Any]])?.compactMap { $0["state"] as? [String: String] }
        XCTAssertEqual(states, [["revision": "one", "version": "1.3.0"], ["revision": "tip", "branch": "main"]])
        // Everything is here and locked, so nothing is asked again until someone wants newer versions.
        try await store.download(for: folder)
        paths = await asked.paths
        XCTAssertEqual(paths.count, 4)
        try await store.download(for: folder, newest: true)
        paths = await asked.paths
        XCTAssertEqual(paths.count, 6)
    }
    /// Packages that need one another, each as its manifest's list of what it needs.
    private func store(_ needs: [String: String], tags: [String]) throws -> PackageStore {
        var zips: [String: Data] = [:]
        for (name, list) in needs {
            let source = root.appendingPathComponent("repo-" + name.replacingOccurrences(of: "/", with: "-")), zip = source.appendingPathExtension("zip")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try Data("let package = Package(name: \"X\", dependencies: [\(list)], targets: [])".utf8).write(to: source.appendingPathComponent("Package.swift"))
            try Zip.pack(folder: source, as: "repo", executables: [], to: zip)
            zips[name] = try Data(contentsOf: zip)
        }
        let all = zips, list = Data(("[" + tags.map { "{\"name\": \"\($0)\", \"commit\": {\"sha\": \"\($0)\"}}" }.joined(separator: ",") + "]").utf8)
        return PackageStore(project: folder, http: { request in
            let parts = request.url!.path.split(separator: "/").map(String.init)
            let body = parts[3] == "tags" ? list : all[parts[1] + "/" + parts[2]] ?? Data()
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
    }
    private func link(_ name: String, _ rule: String) -> String { ".package(url: \"https://github.com/\(name)\", \(rule))" }
    private func versions() throws -> [String: String] {
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text("Package.resolved")).utf8)) as? [String: Any])
        return Dictionary(uniqueKeysWithValues: (file["pins"] as! [[String: Any]]).map { ($0["identity"] as! String, ($0["state"] as! [String: String])["version"]!) })
    }

    func testPackagesThatShareAPackage() async throws {
        try write("project.yml", "packages:\n  A: {url: https://github.com/x/a, from: 1.0.0}\n  B: {url: https://github.com/x/b, from: 1.0.0}\ntargets:\n  A: {type: application, platform: iOS, sources: main.swift}")
        // The newest version that suits both is taken, not the newest for the first.
        let tags = ["1.0.0", "1.2.0", "1.5.0"]
        try await store(["x/a": link("x/log", "from: \"1.0.0\""), "x/b": link("x/log.git", "\"1.1.0\"..<\"1.4.0\""), "x/log": ""], tags: tags).download(for: folder)
        XCTAssertEqual(try versions(), ["a": "1.5.0", "b": "1.5.0", "log": "1.2.0"])

        // Nothing suits both, or the same name comes from two owners.
        func message(_ needs: [String: String]) async -> String {
            for name in [".xphone", "Package.resolved"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
            do { try await store(needs, tags: tags).download(for: folder); return "" } catch { return error.localizedDescription }
        }
        var text = await message(["x/a": link("x/log", "exact: \"1.0.0\""), "x/b": link("x/log", "from: \"1.2.0\""), "x/log": ""])
        XCTAssertTrue(text.contains("a needs 1.0.0, and b needs 1.2.0"), text)
        text = await message(["x/a": link("x/log", "from: \"1.0.0\""), "x/b": link("y/log", "from: \"1.0.0\""), "x/log": "", "y/log": ""])
        XCTAssertTrue(text.contains("x/log") && text.contains("y/log"), text)
    }

    func testPathsStayInTheOpenFolder() async throws {
        try write("main.swift")
        try "targets: {}".write(to: root.appendingPathComponent("out.yml"), atomically: true, encoding: .utf8)
        try write("project.yml", "include: ../out.yml\npackages:\n  P: {path: ../P}\ntargets:\n  A: {type: application, platform: iOS, sources: [main.swift, ../], dependencies: [{package: P}]}")
        let xcode = try XCTUnwrap(Project.xcodeProject(in: folder)).project
        XCTAssertEqual(xcode.warnings.filter { $0.contains("outside the project's folder") }.count, 2)
        XCTAssertThrowsError(try Project.read(folder)) { XCTAssertTrue($0.localizedDescription.contains("outside the project's folder")) }
        // A package's name becomes a folder's name.
        let store = PackageStore(project: folder)
        for link in ["https://github.com/a/..", "https://github.com/a/.git"] {
            XCTAssertThrowsError(try store.location(of: .init(location: .link(link, .branch("main")))))
        }
    }

    private actor Asked {
        var paths: [String] = []
        func add(_ path: String) { paths.append(path) }
    }
}
