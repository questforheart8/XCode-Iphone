import XCTest
@testable import XphoneCore

final class CrashGuardTests: XCTestCase {
    func testTheAppGoesOn() {
        XCTAssertEqual(CrashGuard.run(stack: 1 << 20) { 7 }, .finished(7))
        XCTAssertEqual(CrashGuard.run(stack: 1 << 20) { -1 }, .finished(-1))
        XCTAssertEqual(CrashGuard.run(stack: 1 << 20) { abort() }, .stopped(signal: SIGABRT))
        XCTAssertEqual(CrashGuard.run(stack: 1 << 20) { UnsafeMutablePointer<Int>(bitPattern: 8)!.pointee = 1; return 0 }, .stopped(signal: SIGSEGV))
        // Endless recursion, as in code that is nested too deeply.
        func deeper(_ n: Int32) -> Int32 { n == .max ? 0 : deeper(n + 1) &+ Int32.random(in: 0...1) }
        XCTAssertNotEqual(CrashGuard.run(stack: 1 << 20) { deeper(0) }, .finished(0))
        XCTAssertEqual(CrashGuard.run(stack: 1 << 20) { 3 }, .finished(3))
    }
}
