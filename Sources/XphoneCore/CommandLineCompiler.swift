#if os(macOS) || os(Linux)
import Foundation

/// Runs the same compiler as separate programs, to test builds on a computer.
public struct CommandLineCompiler: Compiler {
    let frontend: URL
    let clang: URL
    let linker: URL

    /// `linker` must be LLVM's own `ld64.lld`. The one in Swift's Linux download refuses to link for iOS.
    public init(frontend: URL, clang: URL, linker: URL) {
        self.frontend = frontend
        self.clang = clang
        self.linker = linker
    }

    public func compileSwift(_ arguments: [String]) throws -> ToolResult {
        try run(frontend, ["-frontend"] + arguments)
    }

    public func compileC(_ arguments: [String]) throws -> ToolResult { try run(clang, ["-cc1"] + arguments) }

    public func link(_ arguments: [String]) throws -> ToolResult { try run(linker, arguments) }

    private func run(_ tool: URL, _ arguments: [String]) throws -> ToolResult {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // A crash must never look like success.
        let code = process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus
        return ToolResult(exitCode: code, log: String(decoding: data, as: UTF8.self))
    }
}
#endif
