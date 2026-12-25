import Foundation
import XCTest
@testable import XphoneCore

/// Uses a tiny made-up `.xip`, because Apple's can't be stored here.
final class SDKTests: FolderTestCase {
    private func big(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }

    private func cpio(_ entries: [(path: String, mode: Int, body: String)]) -> Data {
        func octal(_ value: Int, _ width: Int) -> String {
            let text = String(value, radix: 8)
            return String(repeating: "0", count: width - text.count) + text
        }
        return Data((entries + [("TRAILER!!!", 0, "")]).map { item -> String in
            let isShared = item.path.contains("/shared")  // The same file with several names.
            let head = "070707" + octal(1, 6) + octal(isShared ? 3 : 2, 6) + octal(item.mode, 6) + octal(0, 6) + octal(0, 6) + octal(isShared ? 3 : 1, 6) + octal(0, 6)
            return head + octal(0, 11) + octal(item.path.utf8.count + 1, 6) + octal(item.body.utf8.count, 11) + item.path + "\0" + item.body
        }.joined().utf8)
    }

    private func xip(_ archive: Data, chunk: Int = 100) -> Data {
        var content = Data("pbzx".utf8) + big(chunk, 8)
        var rest = archive[...]
        while true {
            let piece = rest.prefix(chunk)
            rest = rest.dropFirst(chunk)
            content += big(piece.count, 8) + big(piece.count, 8) + piece
            if piece.count < chunk { break }
        }
        let table = Data("""
        <?xml version="1.0"?><xar><toc><file id="1"><data><offset>5</offset><length>9</length></data><name>Metadata</name></file>\
        <file id="2"><data><length>\(content.count)</length><offset>20</offset></data><name>Content</name></file></toc></xar>
        """.utf8)
        // zlib with one block that isn't compressed.
        let size = table.count
        let start = Data([0x78, 0x01, 1, UInt8(size & 255), UInt8(size >> 8), UInt8(~size & 255), UInt8(~size >> 8 & 255)])
        let packed = start + table + big(0, 4)
        let header = Data("xar!".utf8) + big(28, 2) + big(1, 2) + big(packed.count, 8) + big(size, 8) + big(0, 4)
        return header + packed + Data(count: 20) + content
    }

    private func xcode(version: String, without missing: String = "-") -> Data {
        let sdk = "./Xcode.app" + CPIOReader.sdkMarker, tools = "./Xcode.app" + CPIOReader.toolchainMarker
        return xip(cpio([
            ("./Xcode.app/Contents/Developer/Applications/big.bin", 0o100644, String(repeating: "x", count: 1000)),
            (sdk + "SDKSettings.json", 0o100644, "{\"Version\":\"\(version)\"}"),
            (sdk + "usr/lib/libSystem.tbd", 0o100644, "tbd"),
            (sdk + "usr/lib/libc.tbd", 0o120755, "libSystem.tbd"),
            (sdk + "usr/lib/shared1.tbd", 0o100644, ""), (sdk + "usr/lib/shared2.tbd", 0o100644, "same"), (sdk + "usr/lib/shared3.tbd", 0o100644, ""),
            (sdk + "usr/lib/outside", 0o120755, "../../../../../../other"),
            (tools + "swift/iphoneos/libswiftCompatibility56.a", 0o100644, "a"),
            (tools + "swift/macosx/libswiftCompatibility56.a", 0o100644, "wrong"),
            ("./Xcode.app/Contents/Info.plist", 0o100644, "after"),
            // Parts of the SDK can also come after the rest of Xcode.
        ] + SDKStore.neededParts.filter { $0.hasPrefix("iPhoneOS.sdk/") && !$0.contains("libSystem") && !$0.contains(missing) }.map {
            (sdk + $0.dropFirst("iPhoneOS.sdk/".count), 0o100644, "part")
        }))
    }

    func testImport() throws {
        let file = root.appendingPathComponent("Xcode.xip"), store = SDKStore(root: root.appendingPathComponent("sdk"), swiftResources: root)
        try xcode(version: "26.5").write(to: file)
        var last = 0.0
        try store.importXcode(file) { last = $0 }
        XCTAssertGreaterThan(last, 0.9)
        XCTAssertEqual(store.status, .needsPreparing)
        let sdk = root.appendingPathComponent("sdk/iPhoneOS.sdk")
        XCTAssertEqual(try String(contentsOf: sdk.appendingPathComponent("usr/lib/libc.tbd"), encoding: .utf8), "tbd")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("sdk/lib/libswiftCompatibility56.a"), encoding: .utf8), "a")
        for number in 1...3 { XCTAssertEqual(try String(contentsOf: sdk.appendingPathComponent("usr/lib/shared\(number).tbd"), encoding: .utf8), "same") }
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: sdk.appendingPathComponent("usr/lib/outside").path))

        try xcode(version: "26.5", without: "Foundation.swiftmodule").write(to: file)
        assertThrows(ArchiveError.incompleteSDK(["System/Library/Frameworks/Foundation.framework/Modules/Foundation.swiftmodule"])) { try store.importXcode(file) { _ in } }

        // A wrong or broken download leaves the SDK that is already there.
        for bad in [xcode(version: "18.0"), xcode(version: "26.5").prefix(1500), Data("hello world, this is not an archive at all".utf8)] {
            try Data(bad).write(to: file)
            XCTAssertThrowsError(try store.importXcode(file) { _ in })
            XCTAssertEqual(store.status, .needsPreparing)
        }
    }

    func testStopsEarly() throws {
        let file = root.appendingPathComponent("Xcode.xip")
        var store = SDKStore(root: root.appendingPathComponent("sdk"), swiftResources: root), last = 0.0
        // The version is known long before the end.
        let sdk = "./Xcode.app" + CPIOReader.sdkMarker
        try xip(cpio([(sdk + "SDKSettings.json", 0o100644, "{\"Version\":\"18.0\"}"), (sdk + "big", 0o100644, String(repeating: "x", count: 5000))])).write(to: file)
        assertThrows(ArchiveError.wrongSDK(found: "18.0", needed: "26.5")) { try store.importXcode(file) { last = $0 } }
        XCTAssertLessThan(last, 0.3)
        store.neededSpace = .max
        XCTAssertThrowsError(try store.importXcode(file) { _ in }) { XCTAssertTrue("\($0)".contains("noSpace")) }
        // Numbers in the archive have no sign.
        let reader = CPIOReader(root: root)
        let head = String(decoding: cpio([("a", 0o100644, "")]), as: UTF8.self)
        XCTAssertThrowsError(try reader.add(Data((head.prefix(65) + "-0000000001" + head.dropFirst(76)).utf8)))
    }

    func testPrepare() throws {
        let swift = root.appendingPathComponent("swift"), file = root.appendingPathComponent("Xcode.xip")
        for part in ["shims/module.modulemap", "clang/include/stddef.h", "iphoneos/Swift.swiftmodule/arm64-apple-ios.swiftmodule"] {
            let target = swift.appendingPathComponent(part)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: target)
        }
        let store = SDKStore(root: root.appendingPathComponent("sdk"), swiftResources: swift), compiler = FakeCompiler()
        XCTAssertEqual(store.status, .missing)
        try xcode(version: "26.5").write(to: file)
        try store.importXcode(file) { _ in }
        try store.prepare(with: compiler)
        XCTAssertEqual(store.status, .ready)
        XCTAssertEqual(compiler.swiftTexts["Prepare.swift"], "import SwiftUI\n")
        try FileManager.default.removeItem(at: root.appendingPathComponent("sdk/iPhoneOS.sdk/usr/include"))
        XCTAssertEqual(store.status, .incomplete)
        XCTAssertThrowsError(try store.prepare(with: compiler))
        try store.remove()
        XCTAssertEqual(store.status, .missing)
    }
}
