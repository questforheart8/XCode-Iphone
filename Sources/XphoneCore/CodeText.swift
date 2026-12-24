import Foundation

/// Finds the parts of Swift and C code that the editor colours.
public enum Highlighter {
    public enum Kind: Sendable { case comment, string, number, keyword, attribute, type }

    private static let keywords = """
    actor as associatedtype async await break case catch class continue convenience default defer deinit didSet do else enum \
    extension fallthrough false fileprivate final for func get guard if import in indirect init inout internal is isolated lazy let \
    mutating nil nonisolated nonmutating open operator override postfix precedencegroup prefix private protocol public repeat \
    required rethrows return self Self sending set some any static struct subscript super switch throw throws true try typealias \
    unowned var weak where while willSet
    """
    private static let cKeywords = """
    auto break case char const continue default do double else enum extern float for goto if int long nil NO nullptr return self \
    short signed sizeof static struct super switch template this typedef union unsigned using virtual void volatile while YES \
    bool class public private protected namespace new delete true false id instancetype BOOL
    """

    /// A Swift text can have code in it, with texts of its own.
    private static let swiftText = {
        let inner = #""(?:\\.|[^"\\\n])*""#
        let level1 = #"(?:[^()"\n]|"# + inner + #"|\((?:[^()"\n]|"# + inner + #"|\([^()\n]*\))*\))*"#
        let raw = ["##", "#"].map { $0 + "\"[\\s\\S]*?\"" + $0 }.joined(separator: "|")
        return raw + #"|"(?:\\\("# + level1 + #"\)|\\.|[^"\\\n])*"?"#
    }()
    private static let cText = #""(?:\\.|[^"\\\n])*"?"#

    private static func expression(_ keywords: String, text: String, attributes: String) -> NSRegularExpression {
        let words = keywords.split(separator: " ").joined(separator: "|")
        // Order matters: a comment or string is matched whole, so nothing inside it gets coloured.
        return try! NSRegularExpression(pattern: #"(//[^\n]*|/\*[\s\S]*?(?:\*/|\z))"#
            + ##"|(#*"""[\s\S]*?(?:"""#*|\z)|"## + text + ")"
            + #"|(\b(?:0x[0-9a-fA-F_]+|[0-9][0-9_]*(?:\.[0-9_]+)?(?:[eE][+-]?[0-9]+)?)\b)"#
            + "|(\(attributes))|(\\b(?:\(words))\\b)|(\\b[A-Z][A-Za-z0-9_]*\\b)")
    }
    private static let swift = expression(keywords, text: swiftText, attributes: ##"[@#][A-Za-z_]+"##)
    private static let c = expression(cKeywords, text: cText, attributes: ##"[@#]\s*[A-Za-z_]+"##)
    private static let kinds: [Kind] = [.comment, .string, .number, .attribute, .keyword, .type]

    public static func canColor(_ fileExtension: String) -> Bool {
        ["swift", "h", "m", "mm", "c", "cc", "cpp", "hpp", "cxx"].contains(fileExtension.lowercased())
    }

    public static func parts(of text: String, fileExtension: String) -> [(range: NSRange, kind: Kind)] {
        guard canColor(fileExtension) else { return [] }
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return (fileExtension.lowercased() == "swift" ? swift : c).matches(in: text, range: whole).compactMap { match in
            for (index, kind) in kinds.enumerated() where match.range(at: index + 1).location != NSNotFound {
                return (match.range, kind)
            }
            return nil
        }
    }
}

/// Suggests names while typing. It knows names from the project and the iOS SDK, but not types, so it can't tell
/// which members belong to a value, as Xcode does.
public struct CompletionIndex: Sendable {
    private var sdkNames: [String]
    private var projectNames: [String] = []

    public init(sdkNames: [String] = []) { self.sdkNames = sdkNames.sorted() }

    public mutating func setProject(_ texts: [String]) {
        projectNames = Set(texts.flatMap(Self.identifiers)).filter { $0.count > 2 }.sorted()
    }

    /// Project names first, then the SDK's, shortest first. Falls back to ignoring upper and lower case.
    public func suggestions(for prefix: String, limit: Int = 12) -> [String] {
        guard prefix.count >= 2 else { return [] }
        var result: [String] = []
        for names in [projectNames, sdkNames] {
            for name in Self.starting(with: prefix, in: names).sorted(by: { ($0.count, $0) < ($1.count, $1) })
            where name != prefix && !result.contains(name) {
                result.append(name)
                if result.count == limit { return result }
            }
        }
        if result.isEmpty {
            let small = prefix.lowercased()
            result = Array((projectNames + sdkNames).lazy.filter { $0 != prefix && $0.lowercased().hasPrefix(small) }.prefix(limit))
        }
        return result
    }

    private static func starting(with prefix: String, in names: [String]) -> ArraySlice<String> {
        var low = 0, high = names.count
        while low < high {
            let middle = (low + high) / 2
            if names[middle] < prefix { low = middle + 1 } else { high = middle }
        }
        return names[low...].prefix { $0.hasPrefix(prefix) }
    }

    static func identifiers(_ text: String) -> [String] {
        text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.filter { !$0.first!.isNumber }.map(String.init)
    }

    /// The names that a Swift module interface or an Objective-C header declares.
    static func declared(in text: String, isHeader: Bool) -> Set<String> {
        var names: Set<String> = []
        for line in text.split(separator: "\n") {
            if isHeader {
                if line.hasPrefix("@interface") || line.hasPrefix("@protocol") || line.contains("NS_ENUM(") || line.contains("NS_OPTIONS(") {
                    names.formUnion(identifiers(String(line)).filter { $0.count > 3 && $0.hasPrefix("UI") || $0.hasPrefix("NS") && !$0.contains("_") })
                } else if line.hasPrefix("@property"), let end = line.firstIndex(of: ";") {
                    // The name is the last word before any availability notes.
                    let words = identifiers(String(line[..<end])).filter { !$0.contains("_") && $0 != "ios" }
                    if let name = words.last, name.first?.isLowercase == true { names.insert(name) }
                }
                continue
            }
            let words = line.split { !($0.isLetter || $0.isNumber || $0 == "_") }
            for (index, word) in words.enumerated().dropLast()
            where ["func", "var", "let", "struct", "class", "enum", "case", "protocol", "typealias", "actor"].contains(word) {
                let name = words[index + 1]
                if name.count > 2, !name.hasPrefix("_"), !name.first!.isNumber { names.insert(String(name)) }
            }
        }
        return names
    }
}

extension SDKStore {
    /// Names from the SDK's main modules, for suggestions in the editor. Collected once and then kept in a file.
    public func completionNames() -> [String] {
        let saved = root.appendingPathComponent("names.txt"), fm = FileManager.default
        if let text = try? String(contentsOf: saved, encoding: .utf8) { return text.split(separator: "\n").map(String.init) }
        let sdk = root.appendingPathComponent("iPhoneOS.sdk"), frameworks = sdk.appendingPathComponent("System/Library/Frameworks")
        var names: Set<String> = []
        for module in [sdk.appendingPathComponent("usr/lib/swift/Swift.swiftmodule")]
            + ["SwiftUI", "SwiftUICore", "Foundation", "Combine"].map({ frameworks.appendingPathComponent("\($0).framework/Modules/\($0).swiftmodule") }) {
            let files = (try? fm.contentsOfDirectory(at: module, includingPropertiesForKeys: nil)) ?? []
            if let file = files.filter({ $0.lastPathComponent.hasPrefix("arm64") && $0.pathExtension == "swiftinterface" })
                .min(by: { $0.path.count < $1.path.count }), let text = try? String(contentsOf: file, encoding: .utf8) {
                names.formUnion(CompletionIndex.declared(in: text, isHeader: false))
            }
        }
        for framework in ["UIKit", "Foundation"] {
            let folder = frameworks.appendingPathComponent("\(framework).framework/Headers")
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                if let text = try? String(contentsOf: file, encoding: .utf8) { names.formUnion(CompletionIndex.declared(in: text, isHeader: true)) }
            }
        }
        let list = names.sorted()
        if !list.isEmpty { try? Data(list.joined(separator: "\n").utf8).write(to: saved, options: .atomic) }
        return list
    }
}
