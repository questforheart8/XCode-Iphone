import Foundation
import XCTest
@testable import XphoneCore

final class PictureTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    @discardableResult private func write(_ path: String, _ text: String) throws -> URL {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func pdf(_ body: String, _ head: String = "viewBox=\"0 0 24 24\"") throws -> String {
        String(decoding: try SVG(Data("<svg xmlns=\"http://www.w3.org/2000/svg\" \(head)>\(body)</svg>".utf8)).pdf(), as: UTF8.self)
    }

    func testPaths() {
        XCTAssertEqual(VectorPath(svg: "M1 2h3v-4z").pdf, "1 2 m\n4 2 l\n4 -2 l\nh")
        // Numbers may touch each other, and flags of an arc too.
        XCTAssertEqual(VectorPath(svg: "M0 0.5.5-1").pdf, "0 0.50000 m\n0.50000 -1 l")
        let half = VectorPath(svg: "M0 0a5 5 0 0110 0").box
        XCTAssertEqual(half?.width ?? 0, 10, accuracy: 0.01)
        XCTAssertEqual(half?.height ?? 0, 5, accuracy: 0.01)
    }

    func testStylesInSVG() throws {
        let text = try pdf("<style>.a{fill:#f00} #b{fill:blue}</style><g fill=\"lime\"><path d=\"M0 0h1\"/><path class=\"a\" d=\"M0 0h2\"/><path id=\"b\" class=\"a\" d=\"M0 0h3\"/><path class=\"a\" style=\"fill:none;stroke:#fff\" d=\"M0 0h4\"/></g>")
        for part in ["0 1 0 rg\n0 0 m\n1 0 l", "1 0 0 rg\n0 0 m\n2 0 l", "0 0 1 rg\n0 0 m\n3 0 l", "1 1 1 RG"] { XCTAssertTrue(text.contains(part), part) }
        XCTAssertTrue(text.contains("/MediaBox [0 0 24 24]"))
    }

    func testRefusesWhatItCannotDraw() {
        for (body, what) in [("<text>Hi</text>", "text"), ("<g filter=\"url(#f)\"><path d=\"M0 0h1\"/></g>", "a filter, such as a shadow or blur"),
                             ("<path fill=\"url(#p)\" d=\"M0 0h1\"/><pattern id=\"p\"/>", "a pattern as a colour"),
                             ("<g id=\"a\"><use href=\"#a\"/></g>", "parts that contain themselves")] {
            XCTAssertThrowsError(try pdf(body)) { XCTAssertEqual($0 as? SVG.Unsupported, .init(what: what)) }
        }
        XCTAssertThrowsError(try SVG(Data("nothing".utf8)))
    }

    func testLimitsRepeatedShapes() throws {
        let body = (1...8).map { level in "<g id=\"g\(level)\">" + (0..<10).map { _ in level == 1 ? "<rect width=\"1\" height=\"1\"/>" : "<use href=\"#g\(level - 1)\"/>" }.joined() + "</g>" }
        XCTAssertThrowsError(try pdf("<defs>\(body.joined())</defs><use href=\"#g8\"/>")) { XCTAssertEqual(($0 as? SVG.Unsupported)?.what, "too many shapes") }
        XCTAssertNoThrow(try pdf("<defs>\(body.joined())</defs><use href=\"#g3\"/>"))
    }

    func testIconComposer() throws {
        try write("App.icon/Assets/a.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100\" height=\"100\"><rect width=\"100\" height=\"100\" fill=\"red\"/></svg>")
        try write("App.icon/icon.json", """
            {"fill-specializations":[{"value":{"solid":"srgb:0,0,1,1"}},{"appearance":"dark","value":{"solid":"srgb:0,0,0,1"}}],
             "groups":[{"layers":[{"image-name":"a.svg","position":{"scale":2,"translation-in-points":[10,20]}},{"image-name":"gone.svg","hidden":true}]}]}
            """)
        let text = String(decoding: try IconComposer(folder.appendingPathComponent("App.icon")).pdf(), as: UTF8.self)
        XCTAssertTrue(text.contains("0 0 1 rg 0 0 1024 1024 re f"))
        // 100 points at twice the size, 10 to the right of the middle and 20 below it.
        XCTAssertTrue(text.contains("2 0 0 -2 422 592 cm"), text)
        XCTAssertThrowsError(try IconComposer.color("weird"))
        XCTAssertEqual(try IconComposer.color("display-p3:1,1,1,0.5").red, 1, accuracy: 0.001)

        try write("Main.swift", "import SwiftUI\n@main struct A: App { var body: some Scene { WindowGroup { Text(\"\") } } }\n")
        XCTAssertEqual(try Project.read(folder).icon?.lastPathComponent, "App.icon")
    }

    func testSVGInACatalog() throws {
        let set = "Assets.xcassets/star.imageset/"
        try write(set + "star.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1 1\"><path d=\"M0 0h1\"/></svg>")
        try write(set + "Contents.json", "{\"images\":[{\"filename\":\"star.svg\",\"idiom\":\"universal\"}],\"properties\":{\"template-rendering-intent\":\"template\"}}")
        try write("Assets.xcassets/word.imageset/w.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\"><text>W</text></svg>")
        try write("Assets.xcassets/word.imageset/Contents.json", "{\"images\":[{\"filename\":\"w.svg\"}]}")
        let catalog = try AssetCatalog(folder.appendingPathComponent("Assets.xcassets"))
        XCTAssertEqual(catalog.drawings.map(\.path), ["star@2x.png", "star@3x.png"])
        XCTAssertEqual(catalog.templateNames, ["star"])
        XCTAssertEqual(catalog.problems, ["word.imageset was left out: it uses text, which Xphone can't draw."])
        XCTAssertEqual(catalog.skipped, [])
        let source = try XCTUnwrap(AppSupport.source(darkPictures: false, templates: ["star"], accent: nil))
        XCTAssertTrue(source.contains("{ \"star\", 0 }"))
    }

    func testChangingACatalog() throws {
        let catalog = folder.appendingPathComponent("Assets.xcassets"), editor = CatalogEditor(catalog)
        try write("Assets.xcassets/Contents.json", "{}")
        let light = try write("in/moon.png", "light"), dark = try write("in/dark/moon.png", "dark")
        var moon = try editor.addPicture(light)
        try editor.setPicture(dark, of: moon, isDark: true)
        XCTAssertEqual(editor.picture(of: moon, isDark: false)?.lastPathComponent, "moon.png")
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(editor.picture(of: moon, isDark: true)), encoding: .utf8), "dark")
        XCTAssertThrowsError(try editor.addPicture(dark, name: "Moon"))
        XCTAssertThrowsError(try editor.addPicture(write("in/a.txt", "")))
        XCTAssertThrowsError(try editor.rename(moon, to: "a/b"))

        // What it doesn't know stays.
        try write("Assets.xcassets/moon.imageset/pad.png", "pad")
        let file = moon.folder.appendingPathComponent("Contents.json")
        var contents = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        contents["images"] = (contents["images"] as? [Any] ?? []) + [["filename": "pad.png", "idiom": "ipad"]]
        contents["properties"] = ["localizable": true]
        try JSONSerialization.data(withJSONObject: contents).write(to: file)
        try editor.setTemplate(true, of: moon)
        XCTAssertTrue(editor.isTemplate(moon))
        try editor.setTemplate(false, of: moon)
        try editor.setPicture(nil, of: moon, isDark: true)
        XCTAssertNil(editor.picture(of: moon, isDark: true))
        let after = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(after.contains("localizable") && after.contains("pad.png") && !after.contains("template"))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: moon.folder.path)), ["moon.png", "pad.png", "Contents.json"])

        moon = try editor.rename(moon, to: "Night")
        let color = AssetCatalog.Color(light: .init(red: 1, green: 0.5, blue: 0, alpha: 1), dark: .init(red: 0, green: 0.25, blue: 1, alpha: 0.5, isWide: true))
        let tint = try editor.addColor("Tint", color)
        XCTAssertEqual(editor.color(of: tint), color)
        XCTAssertEqual(try editor.items().map(\.name), ["Night", "Tint"])
        XCTAssertEqual(try AssetCatalog(catalog).colors["Tint"], color)
        try editor.delete(tint)
        XCTAssertEqual(try editor.items().map(\.name), ["Night"])
    }
}
