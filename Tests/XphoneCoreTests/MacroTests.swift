import XCTest
@testable import XphoneCore

/// The rewritten code was also compiled and run with Swift 6.3.2 on Linux, in Swift 5 and Swift 6 mode.
final class MacroTests: XCTestCase {
    private func clean(_ text: String) -> String {
        MacroReplacer.clean(text, observable: Set(MacroReplacer.observableClasses(in: text)))
    }

    func testObservable() {
        let result = clean("""
        @Observable final class A<T>: P where T: Q {
            private(set) var list: [Int] = [], name = "@Observable class X { var y = 1 }"
            var note: String? // var z
            var sum: Int { list.count }
            @ObservationIgnored var cache = 1
            static var shared = 1
            lazy var slow = 1
            let id: Int; var tap: @MainActor () -> Void = {}
            func f() { var local = 1; local += 1 }
        }
        @Observable class B: A<Int> { var extra = 1 { didSet {} } }
        struct S { var plain = 1 }
        """).components(separatedBy: "\n")
        XCTAssertEqual(result, [
            " final class A<T>: P , XphoneObservable where T: Q { public nonisolated let xphoneRegistrar = Observation.ObservationRegistrar();",
            "    @XphoneObserved private(set) var list: [Int] = [], name = \"@Observable class X { var y = 1 }\"",
            "    @XphoneObserved var note: String? = nil // var z",
            "    var sum: Int { list.count }",
            "     var cache = 1",
            "    static var shared = 1",
            "    lazy var slow = 1",
            "    let id: Int; @XphoneObserved var tap: @MainActor () -> Void = {}",
            "    func f() { var local = 1; local += 1 }",
            "}",
            " class B: A<Int> { @XphoneObserved var extra = 1 { didSet {} } }",
            "struct S { var plain = 1 }",
        ])
    }

    func testEntry() {
        let result = clean("extension EnvironmentValues {\n    @Entry var size = 1.5\n    @Entry public var act: (Int) -> Int = { x in\n        x\n    }\n}")
        XCTAssertTrue(result.contains("struct XphoneKey_size: EnvironmentKey { static let defaultValue = 1.5 }; var size: XphoneKey_size.Value { get"), result)
        XCTAssertTrue(result.contains("public static var defaultValue: (Int) -> Int {  { x in\n        x\n    } } }; public var act"), result)
        XCTAssertEqual(result.components(separatedBy: "\n").count, 6, "lines must stay where they are")
    }

    func testOtherMacrosAreExplained() {
        let list = Diagnostic.parse("/a/B.swift:1:1: error: external macro implementation type 'SwiftDataMacros.PersistentModelMacro' could not be found for macro 'Model()'")
        XCTAssertTrue(list[0].message.hasSuffix("Xphone only replaces @Observable, @Entry and #Preview."))
    }
}
