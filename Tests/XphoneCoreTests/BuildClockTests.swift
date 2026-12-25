import XCTest
@testable import XphoneCore

final class BuildClockTests: XCTestCase {
    private func time(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    func testTellsHowFarABuildIs() throws {
        var last = BuildClock(at: time(0))
        last.begin("Compiling 21 Swift files", at: time(0))
        last.begin("Linking", at: time(80))
        last.begin("Packing the IPA", at: time(95))
        last.finish(at: time(100))
        XCTAssertEqual(last.steps.map(\.seconds), [80, 15, 5])
        XCTAssertEqual(last.seconds(at: time(500)), 100)

        var next = BuildClock(at: time(1000))
        XCTAssertNil(next.part(comparedWith: last, at: time(1000)))
        next.begin("Compiling 1 Swift file", at: time(1000))
        XCTAssertNil(next.part(comparedWith: nil, at: time(1040)))
        XCTAssertEqual(try XCTUnwrap(next.part(comparedWith: last, at: time(1040))), 0.4, accuracy: 0.001)
        // Slower than last time: it waits at the end of the step.
        XCTAssertEqual(try XCTUnwrap(next.part(comparedWith: last, at: time(1300))), 0.8, accuracy: 0.001)
        XCTAssertEqual(next.upcoming(after: last), ["Linking", "Packing the IPA"])
        next.begin("Packing the IPA", at: time(1300))
        XCTAssertEqual(try XCTUnwrap(next.part(comparedWith: last, at: time(1400))), 0.98, accuracy: 0.001)
        next.finish(at: time(1401))
        XCTAssertEqual(next.part(comparedWith: last), 1)
        XCTAssertEqual(next.upcoming(after: last), [])
    }

    func testMatchesStepsWithTheSameNameInOrder() throws {
        var last = BuildClock(at: time(0))
        for (index, name) in ["Compiling a.c", "Compiling a.c", "Linking"].enumerated() { last.begin(name, at: time(Double(index) * 10)) }
        last.finish(at: time(30))
        var next = BuildClock(at: time(0))
        next.begin("Compiling a.c", at: time(0))
        XCTAssertEqual(next.upcoming(after: last), ["Compiling a.c", "Linking"])
        next.begin("Compiling a.c", at: time(10))
        XCTAssertEqual(next.upcoming(after: last), ["Linking"])
        next.begin("Something new", at: time(20))
        XCTAssertEqual(next.upcoming(after: last), [])
        XCTAssertNil(next.part(comparedWith: last, at: time(21)))
        XCTAssertEqual(try JSONDecoder().decode(BuildClock.self, from: JSONEncoder().encode(last)), last)
        XCTAssertEqual([BuildClock.text(5.9), BuildClock.text(723)], ["0:05", "12:03"])
    }
}
