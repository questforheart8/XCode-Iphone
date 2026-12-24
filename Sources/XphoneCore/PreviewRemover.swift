import Foundation

/// Blanks out `#Preview { ... }` blocks. They only feed Xcode's preview window, and they need a compiler plug-in
/// that can't run on iPhone. Line numbers stay the same, so error messages still point to the right place.
enum PreviewRemover {
    static func clean(_ source: String) -> String {
        guard source.contains("#Preview") else { return source }
        var characters = Array(source)
        var index = 0
        while index < characters.count {
            if let next = skipText(characters, index) {
                index = next
            } else if matches(characters, index, "#Preview"), let end = blockEnd(characters, index + 8) {
                for place in index..<end where !characters[place].isNewline { characters[place] = " " }
                index = end
            } else {
                index += 1
            }
        }
        return String(characters)
    }

    /// The end of `("Name", traits: ...) { ... }`, or nil if this isn't a preview block.
    private static func blockEnd(_ text: [Character], _ start: Int) -> Int? {
        var index = start, depth = 0
        while index < text.count {
            if let next = skipText(text, index) { index = next; continue }
            switch text[index] {
            case "(", "{", "[": depth += 1
            case ")", "]": depth -= 1
            case "}":
                depth -= 1
                if depth == 0 { return index + 1 }
            default:
                if depth == 0, !text[index].isWhitespace { return nil }
            }
            if depth < 0 { return nil }
            index += 1
        }
        return nil
    }

    /// If a comment or string starts here, the place after it.
    static func skipText(_ text: [Character], _ start: Int) -> Int? {
        if matches(text, start, "//") {
            return text[start...].firstIndex(where: \.isNewline) ?? text.count
        }
        if matches(text, start, "/*") {
            var index = start + 2, depth = 1
            while index < text.count, depth > 0 {
                if matches(text, index, "/*") { depth += 1; index += 2 }
                else if matches(text, index, "*/") { depth -= 1; index += 2 }
                else { index += 1 }
            }
            return index
        }
        // `#"raw text"#` can hold quotes and backslashes.
        var hashes = 0
        while start + hashes < text.count, text[start + hashes] == "#" { hashes += 1 }
        let open = start + hashes, marks = String(repeating: "#", count: hashes)
        guard open < text.count, text[open] == "\"" else { return nil }
        let quote = matches(text, open, "\"\"\"") ? "\"\"\"" : "\""
        var index = open + quote.count
        while index < text.count {
            if matches(text, index, "\\" + marks) {
                index += 1 + hashes
                guard index < text.count, text[index] == "(" else { index += 1; continue }
                // Code inside the text can have text of its own.
                var depth = 0
                repeat {
                    if let next = skipText(text, index) { index = next; continue }
                    if text[index] == "(" { depth += 1 }
                    if text[index] == ")" { depth -= 1 }
                    index += 1
                } while index < text.count && depth > 0
                continue
            }
            if matches(text, index, quote + marks) { return index + quote.count + hashes }
            if quote.count == 1, text[index].isNewline { return index }
            index += 1
        }
        return text.count
    }

    private static func matches(_ text: [Character], _ index: Int, _ word: String) -> Bool {
        index + word.count <= text.count && zip(text[index...], word).allSatisfy { $0 == $1 }
    }
}
