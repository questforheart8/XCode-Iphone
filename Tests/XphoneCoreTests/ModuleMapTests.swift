import XCTest
@testable import XphoneCore

final class ModuleMapTests: XCTestCase {
    func testNamesOnlyMapsThatTheirFolderDoesNotName() throws {
        let sdk = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: sdk) }
        for (folder, text) in ["same": "module same [system] {\n  module inner { }\n}\n", "other": "// Text\nmodule Other {\n}\n", "none": ""] {
            let place = sdk.appendingPathComponent("usr/include/" + folder)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            if !text.isEmpty { try text.write(to: place.appendingPathComponent("module.modulemap"), atomically: true, encoding: .utf8) }
        }
        let layout = SDKLayout(sdk: sdk, sdkVersion: "26.5", swiftResources: URL(fileURLWithPath: "/swift"), moduleCache: URL(fileURLWithPath: "/cache"))
        XCTAssertEqual(layout.moduleMapArguments, ["-fmodule-map-file=\(sdk.path)/usr/include/other/module.modulemap"])
        XCTAssertTrue(layout.swiftArguments(deploymentTarget: "16.0").contains("/swift/shims"))
    }
}
