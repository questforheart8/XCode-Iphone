import Foundation

/// The parts of YAML that people use in settings files: maps, lists, `[a, b]` and `{a: b}`, quotes, long texts,
/// comments, and `&name` / `*name` / `<<` for repeated parts.
indirect enum Yaml: Equatable {
    /// `isQuoted` texts are never numbers or yes/no values.
    case text(String, isQuoted: Bool), list([Yaml]), map([String: Yaml])

    struct Failure: Error, LocalizedError {
        let line: Int
        var errorDescription: String? { "Line \(line) can't be understood" }
    }

    var text: String? { if case .text(let text, _) = self { return text } else { return nil } }
    var items: [Yaml] { if case .list(let items) = self { return items } else { return [] } }
    var map: [String: Yaml] { if case .map(let map) = self { return map } else { return [:] } }
    subscript(key: String) -> Yaml? { map[key] }
    /// A list of texts, or one text on its own.
    var texts: [String] { text.map { $0.isEmpty ? [] : [$0] } ?? items.compactMap(\.text) }

    var flag: Bool? {
        guard case .text(let text, false) = self else { return nil }
        switch text.lowercased() {
        case "true", "yes", "on": return true
        case "false", "no", "off": return false
        default: return nil
        }
    }

    /// As it goes into an Info.plist.
    var plist: Any? {
        switch self {
        case .list(let items): return items.compactMap(\.plist)
        case .map(let map): return map.compactMapValues(\.plist)
        case .text(let text, true): return text
        case .text(let text, false):
            if ["", "~", "null"].contains(text) { return nil }
            return flag ?? Int(text) ?? Double(text) ?? text
        }
    }

    /// Lets `other` win where both say something. Lists are joined.
    func merging(_ other: Yaml) -> Yaml {
        switch (self, other) {
        case (.map(let a), .map(let b)): return .map(a.merging(b) { $0.merging($1) })
        case (.list(let a), .list(let b)): return .list(a + b)
        default: return other
        }
    }

    func replacing(_ values: [String: String]) -> Yaml {
        func fill(_ text: String) -> String { values.reduce(text) { $0.replacingOccurrences(of: "${\($1.key)}", with: $1.value) } }
        switch self {
        case .text(let text, let isQuoted): return .text(fill(text), isQuoted: isQuoted)
        case .list(let items): return .list(items.map { $0.replacing(values) })
        case .map(let map): return .map(Dictionary(map.map { (fill($0.key), $0.value.replacing(values)) }) { $1 })
        }
    }

    static func parse(_ text: String) throws -> Yaml {
        var reader = Reader(lines: text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map(Array.init))
        let result = try reader.block(0)
        reader.skipEmpty()
        guard reader.row >= reader.lines.count || reader.isEnd else { throw Failure(line: reader.row + 1) }
        return result
    }

    private struct Reader {
        var lines: [[Character]]
        var row = 0, anchors: [String: Yaml] = [:], depth = 0

        var failure: Failure { Failure(line: min(row, lines.count - 1) + 1) }
        var isEnd: Bool { row < lines.count && String(lines[row]).hasPrefix("...") }

        func indent(_ line: [Character]) -> Int { line.prefix { $0 == " " }.count }

        mutating func skipEmpty() {
            while row < lines.count {
                let content = lines[row].drop { $0 == " " || $0 == "\t" }
                guard content.isEmpty || content.first == "#" || (row == 0 || indent(lines[row]) == 0) && String(content).hasPrefix("---") else { return }
                row += 1
            }
        }

        func isItem(_ line: [Character], _ column: Int) -> Bool {
            column < line.count && line[column] == "-" && (column + 1 == line.count || line[column + 1] == " ")
        }

        /// The end of a comment-free line.
        func withoutComment(_ line: [Character], from start: Int) -> [Character] {
            var quote: Character?, index = start
            while index < line.count {
                let character = line[index]
                if let open = quote {
                    if character == "\\", open == "\"" { index += 1 } else if character == open { quote = nil }
                } else if (character == "\"" || character == "'"), index == start || " [{,:".contains(line[index - 1]) {
                    quote = character
                } else if character == "#", index == start || line[index - 1] == " " || line[index - 1] == "\t" {
                    break
                }
                index += 1
            }
            var end = min(index, line.count)
            while end > start, line[end - 1] == " " || line[end - 1] == "\t" { end -= 1 }
            return Array(line[min(start, end)..<end])
        }

        /// Splits `key: value`. Nil if there is no key.
        func key(_ content: [Character]) -> (String, Int)? {
            guard let first = content.first, !"[{".contains(first) else { return nil }
            var index = 0
            if first == "\"" || first == "'" {
                index = 1
                while index < content.count, content[index] != first { index += content[index] == "\\" ? 2 : 1 }
                index += 1
                guard index < content.count, content[index] == ":" else { return nil }
                return (String(content[1..<(index - 1)]), index + 1)
            }
            while index < content.count {
                if content[index] == ":", index + 1 == content.count || content[index + 1] == " " {
                    return (String(content[..<index]).trimmingCharacters(in: .whitespaces), index + 1)
                }
                index += 1
            }
            return nil
        }

        /// A value that starts on this line or below, at least `least` spaces in.
        mutating func block(_ least: Int) throws -> Yaml {
            depth += 1
            defer { depth -= 1 }
            guard depth < 64 else { throw failure }
            skipEmpty()
            guard row < lines.count, !isEnd else { return .text("", isQuoted: false) }
            let column = indent(lines[row])
            guard column >= least else { return .text("", isQuoted: false) }
            guard lines[row][column] != "\t" else { throw failure }

            if isItem(lines[row], column) {
                var items: [Yaml] = []
                while row < lines.count, !isEnd, indent(lines[row]) == column, isItem(lines[row], column) {
                    let content = withoutComment(lines[row], from: column + 1).drop { $0 == " " }
                    if content.isEmpty {
                        row += 1
                        items.append(try block(column + 1))
                    } else {
                        // The item goes on as if the dash were a space.
                        lines[row][column] = " "
                        items.append(try block(column + 1))
                    }
                    skipEmpty()
                }
                return .list(items)
            }

            let content = withoutComment(lines[row], from: column)
            guard key(content) != nil else { return try value(content, column: column - 1) }
            var map: [String: Yaml] = [:], inherited: [String: Yaml] = [:]
            while row < lines.count, !isEnd, indent(lines[row]) == column, !isItem(lines[row], column) {
                let content = withoutComment(lines[row], from: column)
                guard let (name, start) = key(content) else { throw failure }
                let rest = Array(content[start...].drop { $0 == " " })
                let result = try value(rest, column: column)
                if name == "<<" {
                    for part in result.items.isEmpty ? [result] : result.items { inherited.merge(part.map) { first, _ in first } }
                } else {
                    map[name] = result
                }
                skipEmpty()
            }
            if row < lines.count, !isEnd, indent(lines[row]) > column { throw failure }
            return .map(inherited.merging(map) { $1 })
        }

        /// What follows a key or a dash. `column` is where the key is. Moves past every line it uses.
        mutating func value(_ content: [Character], column: Int) throws -> Yaml {
            guard let first = content.first else {
                row += 1
                skipEmpty()
                // A list may be as far in as its key.
                if row < lines.count, column >= 0, indent(lines[row]) == column, isItem(lines[row], column) { return try block(column) }
                return try block(column + 1)
            }
            func word() -> (String, [Character]) {
                let name = content.dropFirst().prefix { $0 != " " }
                return (String(name), Array(content.dropFirst(1 + name.count).drop { $0 == " " }))
            }
            switch first {
            case "&":
                let (name, rest) = word()
                let result = try value(rest, column: column)
                anchors[name] = result
                return result
            case "*":
                guard let known = anchors[word().0] else { throw failure }
                row += 1
                return known
            case "!": return try value(word().1, column: column)
            case "|", ">": return longText(folded: first == ">", keepsEnd: !content.contains("-"), column: column)
            case "[", "{", "\"", "'":
                // Can go on for several lines.
                var text = content, index = 0
                while true {
                    index = 0
                    if let result = try flow(text, &index) {
                        guard text[index...].allSatisfy({ $0 == " " }) else { throw failure }
                        row += 1
                        return result
                    }
                    row += 1
                    guard row < lines.count else { throw failure }
                    text += [" "] + withoutComment(lines[row], from: indent(lines[row]))
                }
            default:
                var text = String(content)
                row += 1
                while row < lines.count, indent(lines[row]) > column, !lines[row].allSatisfy({ $0 == " " }) {
                    let more = withoutComment(lines[row], from: indent(lines[row]))
                    guard !more.isEmpty else { break }
                    if key(more) != nil { throw failure }
                    text += " " + String(more)
                    row += 1
                }
                return .text(text, isQuoted: false)
            }
        }

        mutating func longText(folded: Bool, keepsEnd: Bool, column: Int) -> Yaml {
            row += 1
            var found: [String] = [], margin: Int?
            while row < lines.count {
                let line = lines[row], isBlank = line.allSatisfy { $0 == " " }
                if !isBlank {
                    guard indent(line) > column else { break }
                    margin = margin ?? indent(line)
                }
                found.append(isBlank ? "" : String(line.dropFirst(min(margin ?? 0, indent(line)))))
                row += 1
            }
            while found.last == "" { found.removeLast() }
            return .text(found.joined(separator: folded ? " " : "\n") + (keepsEnd ? "\n" : ""), isQuoted: true)
        }

        /// `[a, b]`, `{a: b}` and quoted texts. Nil if the text ends too soon.
        func flow(_ text: [Character], _ index: inout Int) throws -> Yaml? {
            func skip() { while index < text.count, text[index] == " " { index += 1 } }
            func plain() -> String {
                var result = ""
                while index < text.count, !",]}".contains(text[index]) {
                    if text[index] == ":", index + 1 == text.count || text[index + 1] == " " { break }
                    result.append(text[index])
                    index += 1
                }
                return result.trimmingCharacters(in: .whitespaces)
            }
            skip()
            guard index < text.count else { return nil }
            switch text[index] {
            case "[":
                index += 1
                var items: [Yaml] = []
                while true {
                    skip()
                    guard index < text.count else { return nil }
                    if text[index] == "]" { index += 1; return .list(items) }
                    if text[index] == "," { index += 1; continue }
                    let before = index
                    guard let item = try flow(text, &index) else { return nil }
                    guard index > before else { throw failure }
                    items.append(item)
                }
            case "{":
                index += 1
                var map: [String: Yaml] = [:]
                while true {
                    skip()
                    guard index < text.count else { return nil }
                    if text[index] == "}" { index += 1; return .map(map) }
                    if text[index] == "," { index += 1; continue }
                    let before = index
                    guard let name = try flow(text, &index)?.text else { return nil }
                    skip()
                    guard index < text.count else { return nil }
                    guard index > before, text[index] == ":" else { throw failure }
                    index += 1
                    skip()
                    guard index < text.count else { return nil }
                    guard let item = ",}".contains(text[index]) ? .text("", isQuoted: false) : try flow(text, &index) else { return nil }
                    map[name] = item
                }
            case let quote where quote == "\"" || quote == "'":
                index += 1
                var result = ""
                while index < text.count {
                    let character = text[index]
                    index += 1
                    if character == quote {
                        guard quote == "'", index < text.count, text[index] == "'" else { return .text(result, isQuoted: true) }
                        result.append("'")
                        index += 1
                    } else if character == "\\", quote == "\"", index < text.count {
                        result.append(["n": "\n", "t": "\t"][text[index]] ?? text[index])
                        index += 1
                    } else {
                        result.append(character)
                    }
                }
                return nil
            case "*":
                index += 1
                guard let known = anchors[plain()] else { throw failure }
                return known
            default: return .text(plain(), isQuoted: false)
            }
        }
    }
}
