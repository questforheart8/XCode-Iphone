import Foundation

/// Finding and changing names in code. It goes by the names alone, because the compiler library can't answer
/// questions about types. Two things with the same name are therefore treated as one.
public enum CodeTools {
    // MARK: Names

    public static func isName(_ text: String) -> Bool {
        text.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil
    }

    /// The whole word around a place in a text.
    public static func word(at place: Int, in text: String) -> String? {
        let content = text as NSString
        guard place >= 0, place <= content.length else { return nil }
        func isPart(_ index: Int) -> Bool {
            Unicode.Scalar(content.character(at: index)).map { $0 == "_" || CharacterSet.alphanumerics.contains($0) } ?? false
        }
        var start = place, end = place
        while start > 0, isPart(start - 1) { start -= 1 }
        while end < content.length, isPart(end) { end += 1 }
        let word = content.substring(with: NSRange(location: start, length: end - start))
        return isName(word) ? word : nil
    }

    /// The parts of a text that are code: everything but comments, and strings without the `\(…)` in them.
    private static func code(in text: String, _ fileExtension: String) -> [NSRange] {
        let content = text as NSString
        var result: [NSRange] = [], place = 0
        for part in Highlighter.parts(of: text, fileExtension: fileExtension) where part.kind == .comment || part.kind == .string {
            result.append(NSRange(location: place, length: part.range.location - place))
            place = NSMaxRange(part.range)
            guard part.kind == .string, fileExtension.lowercased() == "swift" else { continue }
            var index = part.range.location
            while index + 1 < place {
                guard content.character(at: index) == 92, content.character(at: index + 1) == 40 else {
                    // Skips an escaped character, so `\\(` isn't taken for the start of code.
                    index += content.character(at: index) == 92 ? 2 : 1
                    continue
                }
                let start = index + 2
                var depth = 1
                index = start
                while index < place, depth > 0 {
                    if content.character(at: index) == 40 { depth += 1 } else if content.character(at: index) == 41 { depth -= 1 }
                    index += 1
                }
                result.append(NSRange(location: start, length: max(0, index - 1 - start)))
            }
        }
        result.append(NSRange(location: place, length: content.length - place))
        return result.filter { $0.length > 0 }
    }

    private static func places(of pattern: String, in text: String, _ fileExtension: String) -> [NSRange] {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return [] }
        return code(in: text, fileExtension).flatMap { part in
            expression.matches(in: text, options: .withTransparentBounds, range: part).map { $0.numberOfRanges > 1 ? $0.range(at: 1) : $0.range }
        }
    }

    private static func files(_ scope: FileScope) -> [(url: URL, text: String)] {
        ((try? scope.files(in: scope.root)) ?? []).filter { Highlighter.canColor($0.pathExtension) }
            .compactMap { url in (try? scope.text(of: url)).map { (url, $0) } }
    }

    /// Where a project declares a name. Types come first.
    public static func definitions(of name: String, in folder: URL) -> [FileScope.Match] {
        guard isName(name) else { return [] }
        let scope = FileScope(folder)
        let types = "\\b(?:class|struct|enum|protocol|actor|typealias|associatedtype|@interface|@protocol)\\s+(\(name))\\b"
        let members = "\\b(?:func|var|let|case|macro)\\s+`?(\(name))\\b|^\\s*#define\\s+\(name)\\b|^[A-Za-z_][A-Za-z0-9_ *]*[ *](?:\(name))\\s*\\([^;]*$"
        var found: [[FileScope.Match]] = [[], []]
        for (url, text) in files(scope) {
            let content = text as NSString
            for (rank, pattern) in [types.replacingOccurrences(of: "|@interface|@protocol", with: ""), members].enumerated() {
                let isHeader = url.pathExtension != "swift"
                let pattern = rank == 0 && isHeader ? "(?:@interface|@protocol|\\bstruct|\\benum|\\bclass)\\s+(\(name))\\b" : pattern
                for range in places(of: pattern, in: text, url.pathExtension) {
                    let place = range.location == NSNotFound ? 0 : range.location
                    let line = content.substring(to: place).components(separatedBy: "\n").count
                    let whole = content.substring(with: content.lineRange(for: NSRange(location: place, length: 0)))
                    // C code has lines that look like a declaration but only call something.
                    if isHeader, rank == 1, whole.range(of: "^\\s*(return|else)\\b", options: .regularExpression) != nil { continue }
                    let match = FileScope.Match(path: scope.relative(url), line: line, text: whole.trimmingCharacters(in: .whitespacesAndNewlines))
                    if !found[rank].contains(match) { found[rank].append(match) }
                }
            }
        }
        return found[0] + found[1]
    }

    public struct Uses: Equatable, Sendable {
        public var places = 0, files = 0
        public init() {}
    }

    static func renaming(_ old: String, to new: String, in text: String, fileExtension: String) -> (text: String, count: Int) {
        let found = places(of: "\\b\(old)\\b", in: text, fileExtension).sorted { $0.location > $1.location }
        let result = NSMutableString(string: text)
        for range in found { result.replaceCharacters(in: range, with: new) }
        return (result as String, found.count)
    }

    public static func uses(of name: String, in folder: URL) -> Uses {
        guard isName(name) else { return Uses() }
        return files(FileScope(folder)).reduce(into: Uses()) { total, file in
            let count = places(of: "\\b\(name)\\b", in: file.text, file.url.pathExtension).count
            total.places += count
            if count > 0 { total.files += 1 }
        }
    }

    /// A renaming that was done, which can be taken back.
    public struct Renaming: Sendable {
        public fileprivate(set) var uses = Uses()
        fileprivate var files: [(url: URL, before: String, after: String)] = []
        fileprivate let scope: FileScope

        /// Puts all files back, unless one was edited since.
        public func undo() throws {
            if let edited = files.first(where: { (try? scope.text(of: $0.url)) != $0.after }) { throw ChangedError(path: scope.relative(edited.url)) }
            for file in files { try scope.write(file.before, to: file.url) }
        }
    }
    public struct ChangedError: Error, LocalizedError {
        let path: String
        public var errorDescription: String? { "\(path) was edited after the renaming, so it can't be undone in one step." }
    }

    /// Changes a name everywhere in the project's code, but not in comments and texts. If a file can't be written, none change.
    @discardableResult
    public static func rename(_ old: String, to new: String, in folder: URL) throws -> Renaming {
        guard isName(old), isName(new) else { throw NameError() }
        let scope = FileScope(folder)
        var done = Renaming(scope: scope)
        do {
            for (url, text) in files(scope) {
                let (changed, count) = renaming(old, to: new, in: text, fileExtension: url.pathExtension)
                guard count > 0 else { continue }
                try scope.write(changed, to: url)
                done.files.append((url, text, changed))
                done.uses.places += count
                done.uses.files += 1
            }
        } catch {
            for file in done.files { try? scope.write(file.before, to: file.url) }
            throw error
        }
        return done
    }

    public struct NameError: Error, LocalizedError {
        public var errorDescription: String? { "A name can have only letters, digits and _, and can't start with a digit." }
    }

    // MARK: Indentation

    /// Puts every line at the right depth, as Xcode's Re-Indent does. Only the space at the ends of lines changes.
    public static func indented(_ text: String, fileExtension: String) -> String {
        guard Highlighter.canColor(fileExtension) else { return text }
        let content = text as NSString
        // Lines that start inside a long text or comment must stay as they are. Brackets in texts don't count.
        var fixed: Set<Int> = []
        let plain = NSMutableString(string: text)
        for part in Highlighter.parts(of: text, fileExtension: fileExtension) where part.kind == .comment || part.kind == .string {
            var place = part.range.location
            while true {
                let next = content.range(of: "\n", range: NSRange(location: place, length: NSMaxRange(part.range) - place))
                guard next.location != NSNotFound else { break }
                place = NSMaxRange(next)
                fixed.insert(place)
            }
            // Same length, so that places stay right.
            let blank = part.kind == .comment ? " " : "s"
            let cover = content.substring(with: part.range).utf16.map { $0 == 10 ? "\n" : blank }.joined()
            plain.replaceCharacters(in: part.range, with: cover)
        }

        /// `isMoved` says that the line with the bracket changed place.
        struct Open { let depth: Int, isSwitch: Bool, isList: Bool, isMoved: Bool, line: Int }
        var open: [Open] = [], result: [String] = [], place = 0, previous = "", wasMoved = false, previousDepth = 0, isUneven = false
        let lines = text.components(separatedBy: "\n"), codes = (plain as String).components(separatedBy: "\n")
        guard lines.count == codes.count else { return text }
        for (number, (line, code)) in zip(lines, codes).enumerated() {
            defer { place += (line as NSString).length + 1 }
            let words = code.trimmingCharacters(in: .whitespacesAndNewlines)
            var depth = open.last.map { $0.depth + 1 } ?? 0
            // Leading closing brackets go back to the line that opened them.
            var closers = 0
            for character in words {
                if ")]}".contains(character) { closers += 1 } else if character != " " { break }
            }
            if closers > 0 { depth = open.suffix(closers).first?.depth ?? 0 }
            else if open.last?.isSwitch == true, words.range(of: "^(case\\b|default\\s*:|@unknown\\b)", options: .regularExpression) != nil { depth -= 1 }
            let startsNewList = open.last?.isList == true || previous.isEmpty
            let startsNew = open.last?.isList == true || previous.isEmpty || closers > 0
            let isContinued = !words.isEmpty && !startsNew && (
                words.range(of: "^(\\?|:|&&|\\|\\||[-+*/<>]=? |==|!=|->)", options: .regularExpression) != nil
                || previous.range(of: "(=|,|&&|\\|\\||->|[^:]:|[-+*/] ?)$", options: .regularExpression) != nil
                    && previous.range(of: "^(case|default|@unknown|public:|private:|protected:)\\b.*:$", options: .regularExpression) == nil)
            // The block after a condition of several lines belongs to the first of them.
            let isCondition = isContinued && (previous.range(of: "(,|&&|\\|\\|)$", options: .regularExpression) != nil
                || words.range(of: "^(&&|\\|\\|)", options: .regularExpression) != nil)
            let conditionDepth = isCondition || words.hasSuffix("else {") ? depth : nil
            // `.padding()` goes one step in, except below a closing bracket or another such line.
            let isMember = !startsNewList && words.range(of: "^\\.[A-Za-z_]", options: .regularExpression) != nil
            if isMember { depth = previous.range(of: "^[.)\\]}]", options: .regularExpression) != nil ? previousDepth : depth + 1 }
            else if isContinued { depth += 1 }
            var isMoved = false

            if fixed.contains(place) { result.append(line) }
            else {
                let body = line.trimmingCharacters(in: .whitespaces)
                // C's own commands start at the edge, as people write them.
                let isEdge = fileExtension.lowercased() != "swift" && words.hasPrefix("#")
                var space = isEdge ? "" : String(repeating: "    ", count: max(0, depth))
                let old = String(line.prefix { $0 == " " || $0 == "\t" })
                // Lines that were lined up by hand below their first line stay so, unless that line moved.
                let parentMoved = isContinued || isMember ? wasMoved : open.last?.isMoved ?? false
                if isContinued || isMember || open.last?.isList == true && closers == 0, !parentMoved, old.count > space.count, !old.contains("\t") { space = old }
                isMoved = !body.isEmpty && space != old
                result.append(body.isEmpty ? "" : space + body)
            }
            var base = conditionDepth ?? depth
            for character in words {
                if "([{".contains(character) {
                    let isSwitch = character == "{" && words.range(of: "\\bswitch\\b", options: .regularExpression) != nil
                    open.append(Open(depth: character == "{" ? base : depth, isSwitch: isSwitch, isList: character != "{", isMoved: isMoved, line: number))
                } else if ")]}".contains(character) {
                    guard let last = open.popLast() else { isUneven = true; continue }
                    if last.line != number { base = last.depth }
                }
            }
            if !words.isEmpty { (previous, wasMoved, previousDepth) = (words, isMoved, depth) }
        }
        // Brackets that don't match mean that the code is unfinished or was misread, so it is better left alone.
        return open.isEmpty && !isUneven ? result.joined(separator: "\n") : text
    }
}
