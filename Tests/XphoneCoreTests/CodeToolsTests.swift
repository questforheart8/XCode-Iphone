import Foundation
import XCTest
@testable import XphoneCore

final class CodeToolsTests: FolderTestCase {
    func testDefinitions() throws {
        try write("a.swift", "// class Cat {}\nlet text = \"struct Cat\"\nfinal class Cat {\n    var name = 1\n}\n")
        try write("b.swift", "extension Cat { func name() {} }\nlet c = Cat()\n")
        try write("c.h", "@interface Dog : NSObject\n@end\nint run_dog(int speed);\n")
        try write("c.c", "int run_dog(int speed) {\n    return run_dog(1);\n}\n")
        XCTAssertEqual(CodeTools.definitions(of: "Cat", in: folder), [.init(path: "a.swift", line: 3, text: "final class Cat {")])
        XCTAssertEqual(CodeTools.definitions(of: "name", in: folder).map(\.path), ["a.swift", "b.swift"])
        XCTAssertEqual(CodeTools.definitions(of: "Dog", in: folder).map(\.line), [1])
        XCTAssertEqual(CodeTools.definitions(of: "run_dog", in: folder).map(\.line), [1])
        XCTAssertEqual(CodeTools.definitions(of: "a|b", in: folder), [])
        XCTAssertEqual(CodeTools.word(at: 5, in: "let name = 1"), "name")
        XCTAssertNil(CodeTools.word(at: 9, in: "let name = 1"))
    }

    func testRename() throws {
        try write("a.swift", "// Cat\nstruct Cat {}\nlet a = \"Cat \\(Cat()) Cat\", b = Category()\n")
        try write("b.md", "Cat")
        let uses = CodeTools.uses(of: "Cat", in: folder)
        XCTAssertEqual([uses.places, uses.files], [2, 1])
        let done = try CodeTools.rename("Cat", to: "Dog", in: folder)
        XCTAssertEqual(done.uses, uses)
        try done.undo()
        XCTAssertEqual(CodeTools.uses(of: "Cat", in: folder), uses)
        XCTAssertThrowsError(try done.undo(), "the files aren't as the renaming left them")
        try CodeTools.rename("Cat", to: "Dog", in: folder)
        XCTAssertEqual(text("a.swift"), "// Cat\nstruct Dog {}\nlet a = \"Cat \\(Dog()) Cat\", b = Category()\n")
        XCTAssertEqual(text("b.md"), "Cat")
        XCTAssertThrowsError(try CodeTools.rename("Dog", to: "1 x", in: folder))
    }

    func testIndentation() {
        func check(_ text: String, _ expected: String, _ fileExtension: String = "swift", line: UInt = #line) {
            XCTAssertEqual(CodeTools.indented(text, fileExtension: fileExtension), expected, line: line)
            XCTAssertEqual(CodeTools.indented(expected, fileExtension: fileExtension), expected, line: line)
        }
        check("struct A {\nvar a = [\n1,\n]\n  func b() {\n if a { // {\n     c(\"}\")\n   }\n}\n}\n",
              "struct A {\n    var a = [\n        1,\n    ]\n    func b() {\n        if a { // {\n            c(\"}\")\n        }\n    }\n}\n")
        check("switch a {\ncase 1:\nb()\ndefault: c()\n}", "switch a {\ncase 1:\n    b()\ndefault: c()\n}")
        check("var body: some View {\nText(\"a\")\n.bold()\n}", "var body: some View {\n    Text(\"a\")\n        .bold()\n}")
        // Lines inside a long text are part of the text.
        check("func a() {\nlet b = \"\"\"\n  c\n   d\n  \"\"\"\n}", "func a() {\n    let b = \"\"\"\n  c\n   d\n  \"\"\"\n}")
        check("int a(void) {\nreturn 1;\n}\n", "int a(void) {\n    return 1;\n}\n", "c")
        // Unfinished code stays as it is.
        check("func a() {\nb(\n}", "func a() {\nb(\n}")
        check("- a\n  - b", "- a\n  - b", "md")
    }

    func testPropertyLists() throws {
        let file = "<plist version=\"1.0\"><dict><key>A</key><true/><key>B</key><integer>1</integer><key>C</key><array><string>x</string></array><key>D</key><dict><key>E</key><real>1.5</real></dict></dict></plist>"
        let value = try XCTUnwrap(PlistValue.read(Data(file.utf8)))
        XCTAssertEqual(value, .group(["A": .flag(true), "B": .whole(1), "C": .list([.text("x")]), "D": .group(["E": .decimal(1.5)])]))
        XCTAssertEqual(try PlistValue.read(value.file()), value)
        XCTAssertNil(try PlistValue.read(Data("<plist version=\"1.0\"><array/></plist>".utf8)))
    }
}
