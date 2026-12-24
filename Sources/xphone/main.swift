import Foundation
import XphoneCore

var arguments = Array(CommandLine.arguments.dropFirst())
let proof = arguments.first == "--proof"
if proof { arguments.removeFirst() }
guard arguments.count == 5 else {
    print("usage: xphone [--proof] <project> <work folder> <swift-frontend> <ld64.lld> <toolchain folder>")
    exit(64)
}
let paths = arguments.map { URL(fileURLWithPath: $0) }

do {
    let layout: SDKLayout
    if proof {
        // No Apple files: an open-source standard library module, hand-written UIKit declarations and link stubs.
        layout = SDKLayout(
            sdk: nil, sdkVersion: "16.0", swiftResources: paths[4].appendingPathComponent("swift"),
            moduleSearchPaths: [paths[4].appendingPathComponent("swift/iphoneos"),
                                paths[4].appendingPathComponent("MiniUIKit")],
            librarySearchPaths: [paths[4].appendingPathComponent("stubs")],
            frameworkSearchPaths: [paths[4].appendingPathComponent("stubs")],
            extraSwiftFlags: ["-disable-implicit-concurrency-module-import",
                              "-disable-implicit-string-processing-module-import",
                              "-disable-objc-attr-requires-foundation-module"])
    } else {
        layout = try .prepared(at: paths[4])
    }
    let project = try Project.read(paths[0])
    project.warnings.forEach { print("warning: \($0)") }
    let output = try Builder(compiler: CommandLineCompiler(frontend: paths[2], linker: paths[3]), layout: layout)
        .build(project, in: paths[1]) { print($0) }
    output.warnings.forEach { print($0) }
    print("Built \(output.ipa.path)")
} catch {
    print("error: \(error)")
    exit(1)
}
