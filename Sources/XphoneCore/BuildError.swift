import Foundation

public enum BuildError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case noSwiftFiles
    case noEntryPoint
    case invalidName(String)
    case unsupportedFiles([String])
    case engineMissing(String)
    case engineCannotLinkAgain
    case toolchainIncomplete(String)
    case compileFailed([Diagnostic], log: String)
    case linkFailed(String)
    case notAnIOSExecutable(String)

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .noSwiftFiles:
            return "There are no Swift files in this project."
        case .noEntryPoint:
            return "The project needs a starting point: a main.swift file, or a type marked @main."
        case .invalidName(let name):
            return "\"\(name)\" can't be used as an app name. Use at least one letter."
        case .unsupportedFiles(let files):
            return "Xphone can't build these files yet: " + files.joined(separator: ", ")
        case .engineMissing(let detail):
            return "The compiler could not be loaded: \(detail)"
        case .engineCannotLinkAgain:
            return "The linker can't run again until Xphone is reopened."
        case .toolchainIncomplete(let detail):
            return "The iOS SDK isn't ready: \(detail)"
        case .compileFailed(let diagnostics, let log):
            let errors = diagnostics.filter { $0.severity == .error }
            return errors.isEmpty ? "Compiling failed:\n\(log)" : errors.map(\.description).joined(separator: "\n")
        case .linkFailed(let log):
            return "Linking failed:\n\(log)"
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

    public static func parse(_ log: String) -> [Diagnostic] {
        log.split(separator: "\n").compactMap { rawLine in
            let line = String(rawLine)
            for severity in [Severity.error, .warning, .note] {
                guard let marker = line.range(of: ": \(severity.rawValue): ") else { continue }
                let place = line[..<marker.lowerBound].split(separator: ":", omittingEmptySubsequences: false)
                guard place.count >= 3, let column = Int(place[place.count - 1]),
                      let row = Int(place[place.count - 2]) else { return nil }
                return Diagnostic(file: place.dropLast(2).joined(separator: ":"), line: row, column: column,
                                  severity: severity, message: String(line[marker.upperBound...]))
            }
            return nil
        }
    }
}
