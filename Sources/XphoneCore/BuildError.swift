import Foundation

public enum BuildError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case noSourceFiles
    case noEntryPoint
    case engineMissing(String)
    case engineCannotLinkAgain
    case engineStopped(String)
    case toolchainIncomplete(String)
    case notPrepared(module: String, log: String, found: String)
    case compileFailed([Diagnostic], log: String)
    case linkFailed(String, log: String)
    case invalidSettings(String)
    case notAnIOSExecutable(String)
    case unreadablePicture(String)

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .noSourceFiles:
            return "There are no code files in this project."
        case .noEntryPoint:
            return "The project needs a starting point: a main.swift file, or a type marked @main."
        case .engineMissing(let detail):
            return "The compiler could not be loaded: \(detail)"
        case .engineCannotLinkAgain:
            return "The linker can't run again until Xphone is reopened."
        case .engineStopped(let log):
            let end = log.split(separator: "\n").suffix(12).joined(separator: "\n")
            return "The compiler stopped at a serious error. Your files are safe. Close Xphone and open it again before the next build." + (end.isEmpty ? "" : "\n" + end)
        case .toolchainIncomplete(let detail):
            return "The iOS SDK isn't ready: \(detail)"
        case .notPrepared(let module, let log, let found):
            let errors = log.split(separator: "\n").filter { $0.contains("error:") || $0.contains("no such module") }.prefix(6)
            return "\(module) couldn't be prepared:\n\(errors.isEmpty ? String(log.suffix(600)) : errors.joined(separator: "\n"))\n\n\(found)"
        case .compileFailed(let diagnostics, let log):
            let errors = diagnostics.filter { $0.severity == .error }
            return errors.isEmpty ? "Compiling failed:\n\(log)" : errors.map(\.description).joined(separator: "\n")
        case .linkFailed(let message, _):
            return "Linking failed:\n\(message)"
        case .invalidSettings(let problem):
            return problem
        case .unreadablePicture(let name):
            return "The picture \(name) can't be read."
        case .notAnIOSExecutable(let detail):
            return "The linked file is not a valid iPhone app executable: \(detail)"
        }
    }
}

/// One compiler message, parsed from `path:line:column: severity: text`.
public struct Diagnostic: Equatable, CustomStringConvertible, Sendable {
    public enum Severity: String, Sendable { case error, warning, note }
    public let file: String
    public let line: Int
    public let column: Int
    public let severity: Severity
    public let message: String

    public var description: String {
        "\((file as NSString).lastPathComponent):\(line):\(column): \(severity.rawValue): \(message)"
    }

    /// The same message beside another line.
    public func at(line: Int) -> Diagnostic { Diagnostic(file: file, line: line, column: column, severity: severity, message: message) }

    public static func parse(_ log: String) -> [Diagnostic] {
        log.split(separator: "\n").compactMap { rawLine in
            let line = String(rawLine)
            for severity in [Severity.error, .warning, .note] {
                guard let marker = line.range(of: ": \(severity.rawValue): ") else { continue }
                let place = line[..<marker.lowerBound].split(separator: ":", omittingEmptySubsequences: false)
                guard place.count >= 3, let column = Int(place[place.count - 1]),
                      let row = Int(place[place.count - 2]) else { return nil }
                return Diagnostic(file: place.dropLast(2).joined(separator: ":"), line: row, column: column,
                                  severity: severity, message: explained(String(line[marker.upperBound...])))
            }
            return nil
        }
    }

    /// The compiler's own words for a macro that can't run would send people looking in the wrong place.
    private static func explained(_ message: String) -> String {
        guard message.contains("external macro implementation type") else { return message }
        return message + ". Swift macros can't run on iPhone. Xphone only replaces @Observable, @Entry and #Preview."
    }
}
