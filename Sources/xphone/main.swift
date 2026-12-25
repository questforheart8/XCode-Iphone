import Foundation
import XphoneCore

// The same build as in the app, as a command for testing on a computer.
let usage = """
usage: xphone build [--proof] <project> <work folder> <swift bin folder> <ld64.lld> <toolchain folder>
       xphone import <Xcode .xip> <toolchain folder>
       xphone prepare <swift bin folder> <ld64.lld> <toolchain folder>
       xphone frameworks <swift bin folder> <ld64.lld> <toolchain folder>
       xphone chain <Xcode .xip> <swift bin folder> <ld64.lld> <toolchain folder> <work folder> <project>...
       xphone new <SwiftUI|UIKit> <name> <folder>

The toolchain folder holds "swift", made by scripts/prepare-proof.sh, and "sdk", made by import and prepare.
"""
var arguments = Array(CommandLine.arguments.dropFirst())
let action = arguments.isEmpty ? "" : arguments.removeFirst()
let isProof = arguments.first == "--proof"
if isProof { arguments.removeFirst() }
let counts = ["build": 5, "import": 2, "prepare": 3, "frameworks": 3, "new": 3]
guard counts[action] == arguments.count || (action == "chain" && arguments.count > 5) else {
    print(usage)
    exit(64)
}
let paths = arguments.map { URL(fileURLWithPath: $0) }
let toolchain = action == "chain" ? paths[3] : paths.last!
let store = SDKStore(root: toolchain.appendingPathComponent("sdk"), swiftResources: toolchain.appendingPathComponent("swift"))

/// With XPHONE_ENGINE, the app's own compiler library does the work, in this process and in the same way as on the iPhone.
func compiler(_ bin: URL, _ linker: URL) throws -> Compiler {
    #if canImport(Darwin)
    if let engine = ProcessInfo.processInfo.environment["XPHONE_ENGINE"] { return try EmbeddedCompiler(engine: URL(fileURLWithPath: engine)) }
    #endif
    return CommandLineCompiler(frontend: bin.appendingPathComponent("swift-frontend"), clang: bin.appendingPathComponent("clang"), linker: linker)
}

/// No Apple files: an open-source standard library module, hand-written UIKit declarations and link stubs.
func proofLayout() -> SDKLayout {
    let stubs = toolchain.appendingPathComponent("stubs")
    return SDKLayout(
        sdk: nil, sdkVersion: "16.0", swiftResources: toolchain.appendingPathComponent("swift"),
        moduleCache: paths[1].appendingPathComponent("../ModuleCache").standardized,
        moduleSearchPaths: [toolchain.appendingPathComponent("swift/iphoneos"), toolchain.appendingPathComponent("MiniUIKit")],
        librarySearchPaths: [stubs], frameworkSearchPaths: [stubs],
        extraSwiftFlags: ["-disable-implicit-concurrency-module-import", "-disable-implicit-string-processing-module-import",
                          "-disable-objc-attr-requires-foundation-module"])
}

do {
    switch action {
    case "import":
        var shown = -1
        try store.importXcode(paths[0]) { part in
            if Int(part * 20) > shown { shown = Int(part * 20); print("\(shown * 5)%") }
        }
    case "prepare": try store.prepare(with: try compiler(paths[0], paths[1]), progress: { print($0) })
    case "chain":
        // Everything the app does, in one process, as on the iPhone. Each project is built twice.
        let start = Date()
        func note(_ text: String) {
            var peak = 0
            #if canImport(Darwin)
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            peak = usage.ru_maxrss >> 20
            #endif
            print("[\(Int(Date().timeIntervalSince(start))) s, at most \(peak) MB] \(text)")
            fflush(stdout)
        }
        try store.importXcode(paths[0]) { _ in }
        note("Imported: \(store.status), \(try store.frameworks().count) frameworks")
        let tools = try compiler(paths[1], paths[2])
        try store.prepare(with: tools, progress: note)
        note("Prepared: \(store.status)")
        var failed = 0
        for round in 1...2 {
            for folder in paths[5...] {
                do {
                    let project = try Project.read(folder)
                    let output = try Builder(compiler: tools, layout: try store.layout()).build(project, in: paths[4].appendingPathComponent(folder.lastPathComponent), progress: { _ in })
                    note("Round \(round): built \(output.ipa.lastPathComponent)")
                } catch { failed += 1; note("Round \(round): \(folder.lastPathComponent) failed: \(error.localizedDescription)") }
            }
        }
        exit(failed == 0 ? 0 : 1)
    case "frameworks":
        let tools = try compiler(paths[0], paths[1]), all = try store.frameworks()
        var failed = 0
        for name in all {
            let result = try store.use(name, with: tools)
            if result.exitCode != 0 { failed += 1; print("-- \(name) can't be imported:\n" + result.log.prefix(600)) }
        }
        print("\(all.count - failed) of \(all.count) frameworks can be imported")
    case "new":
        let template: ProjectTemplate = arguments[0] == "UIKit" ? .uiKit : .swiftUI
        print(try template.create(named: arguments[1], bundleIdentifier: "com.xphone.\(arguments[1])", in: paths[2]).path)
    default:
        let project = try Project.read(paths[0])
        project.warnings.forEach { print("warning: \($0)") }
        let output = try Builder(compiler: try compiler(paths[2], paths[3]), layout: isProof ? proofLayout() : store.layout())
            .build(project, in: paths[1], progress: { print($0) })
        output.diagnostics.forEach { print($0) }
        print("Built \(output.ipa.path)")
    }
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
