#if canImport(Darwin)
import Darwin
import Foundation

/// Runs the compiler inside this process, because iOS doesn't let an app start other programs.
/// Uses the C functions exported by the library in `Engine`.
/// Not safe to call from two threads at once: the compiler's messages are read by redirecting stderr.
public final class EmbeddedCompiler: Compiler {
    private typealias Run = @convention(c) (Int32, UnsafePointer<UnsafePointer<CChar>?>?) -> Int32
    private let swift: Run
    private let clang: Run
    private let linker: Run

    public init(engine: URL) throws {
        // Never closed: LLVM keeps global state that doesn't survive unloading.
        guard let handle = dlopen(engine.path, RTLD_NOW | RTLD_LOCAL) else {
            throw BuildError.engineMissing(dlerror().map { String(cString: $0) } ?? engine.path)
        }
        func symbol(_ name: String) throws -> Run {
            guard let address = dlsym(handle, name) else { throw BuildError.engineMissing("\(name) not found") }
            return unsafeBitCast(address, to: Run.self)
        }
        swift = try symbol("xtool_swift_frontend_run")
        clang = try symbol("xtool_clang_frontend_run")
        linker = try symbol("xtool_lld_macho_run")
    }

    public func compileSwift(_ arguments: [String]) throws -> ToolResult { try call(swift, arguments) }

    public func compileC(_ arguments: [String]) throws -> ToolResult { try call(clang, arguments) }

    public func link(_ arguments: [String]) throws -> ToolResult {
        let result = try call(linker, arguments)
        // The engine returns 70 when an earlier link left LLD in a state it can't restart from.
        if result.exitCode == 70 { throw BuildError.engineCannotLinkAgain }
        return result
    }

    /// Shared, because the library can only be loaded once.
    private static var hasStopped = false

    private func call(_ function: @escaping Run, _ arguments: [String]) throws -> ToolResult {
        guard !Self.hasStopped else { throw BuildError.engineStopped("") }
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("xphone-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let file = open(log.path, O_CREAT | O_TRUNC | O_WRONLY, 0o600)
        guard file >= 0 else { throw CocoaError(.fileWriteUnknown) }
        fflush(nil)
        let saved = dup(STDERR_FILENO)
        dup2(file, STDERR_FILENO)
        close(file)

        // Swift's type checker recurses deeply, and secondary threads get only 512 KB by default.
        let outcome = CrashGuard.run(stack: 16 << 20) {
            let strings = arguments.map { strdup($0) }
            defer { strings.forEach { free($0) } }
            var argv = strings.map { $0.map { UnsafePointer($0) } }
            argv.append(nil)
            return argv.withUnsafeBufferPointer { function(Int32(arguments.count), $0.baseAddress) }
        }

        fflush(nil)
        if saved >= 0 {
            dup2(saved, STDERR_FILENO)
            close(saved)
        }
        let text = (try? Data(contentsOf: log)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard case .finished(let code) = outcome else {
            Self.hasStopped = true
            throw BuildError.engineStopped(text)
        }
        return ToolResult(exitCode: code, log: text)
    }
}
#endif
