import Foundation

/// Rewrites the two Swift macros that apps use most, `@Observable` and `@Entry`, as ordinary Swift. Macros are
/// programs that the compiler starts, which iOS doesn't allow. Everything stays on its line, so messages still fit.
enum MacroReplacer {
    /// `observable` holds the names of all classes in the project marked `@Observable`, for subclasses.
    static func clean(_ source: String, observable: Set<String>) -> String {
        var text = source
        if text.contains("@Observable") { text = replaceObservable(text, known: observable) }
        if text.contains("@Entry") { text = replaceEntries(text) }
        return text
    }

    static func observableClasses(in source: String) -> [String] {
        guard source.contains("@Observable"),
              let pattern = try? NSRegularExpression(pattern: #"@Observable\b[^{}]*?\bclass\s+(\w+)"#) else { return [] }
        let text = source as NSString
        return pattern.matches(in: source, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range(at: 1)) }
    }

    /// Goes with every project that uses `@Observable`. A property wrapper can reach the object it is in, as
    /// `@Published` does, and needs no types to be written out.
    static let observationSupport = """
    import Observation

    @available(iOS 17.0, *)
    public protocol XphoneObservable: AnyObject, Observation.Observable {
        nonisolated var xphoneRegistrar: ObservationRegistrar { get }
    }

    @available(iOS 17.0, *)
    @propertyWrapper
    public struct XphoneObserved<Value> {
        private var value: Value
        public init(wrappedValue: Value) { value = wrappedValue }

        @available(*, unavailable, message: "@Observable works only in classes")
        public var wrappedValue: Value {
            get { fatalError() }
            set { fatalError() }
        }

        public static subscript<Object: XphoneObservable>(
            _enclosingInstance object: Object, wrapped property: ReferenceWritableKeyPath<Object, Value>,
            storage storage: ReferenceWritableKeyPath<Object, XphoneObserved<Value>>
        ) -> Value {
            get {
                object.xphoneRegistrar.access(object, keyPath: property)
                return object[keyPath: storage].value
            }
            set {
                object.xphoneRegistrar.withMutation(of: object, keyPath: property) { object[keyPath: storage].value = newValue }
            }
        }
    }

    """

    // MARK: @Observable

    private static func replaceObservable(_ source: String, known: Set<String>) -> String {
        let text = Array(source)
        var result = "", index = 0, depth = 0
        /// How deep the bodies of observable classes are, the innermost last.
        var bodies: [Int] = []
        /// Words in front of the current declaration, and where the first of them is in the result.
        var modifiers: Set<String> = [], first = result.endIndex
        /// Between a word such as `var` and the end of that line, where the words aren't modifiers.
        var isInside = false, brackets = 0
        /// Optional variables start as nil without saying so, but not inside a property wrapper.
        var needsNil: Set<Int> = []

        while index < text.count {
            if needsNil.remove(index) != nil { result += " = nil" }
            if let next = PreviewRemover.skipText(text, index) {
                result += String(text[index..<next])
                index = next
                continue
            }
            let character = text[index]
            if character == "@" || isWord(character) {
                let word = self.word(text, index)
                if word == "@Observable", let header = header(text, index + word.count, known) {
                    result += header.text
                    index = header.end
                    depth += 1
                    bodies.append(depth)
                    modifiers = []
                    isInside = false
                    continue
                }
                index += word.count
                if word == "@ObservationIgnored" {
                    modifiers.insert(word)
                    continue
                }
                if bodies.last == depth, !isInside, brackets == 0 {
                    if modifiers.isEmpty { first = result.endIndex }
                    let isUntouched = modifiers.isDisjoint(with: ["static", "class", "lazy", "weak", "unowned", "@ObservationIgnored"])
                    if word == "var", isUntouched, let end = storedEnd(text, index) {
                        // Attributes must come before words such as `private`.
                        result.insert(contentsOf: "@XphoneObserved ", at: first)
                        if end.isOptional { needsNil.insert(end.place) }
                    }
                    if ["var", "let", "func", "init", "subscript", "deinit", "struct", "enum", "typealias"].contains(word) {
                        modifiers = []
                        isInside = true
                    }
                    else { modifiers.insert(word) }
                }
                result += word
                continue
            }
            if character == "(" { brackets += 1 }
            if character == ")" { brackets -= 1 }
            if character == "{" { depth += 1 }
            if character == "}" {
                if bodies.last == depth { bodies.removeLast() }
                depth -= 1
                modifiers = []
            }
            if bodies.last == depth, brackets == 0, character.isNewline || character == ";" || character == "}" { isInside = false }
            result.append(character)
            index += 1
        }
        return result
    }

    /// From after `@Observable` up to and including the `{` of a class, with what the class needs added.
    private static func header(_ text: [Character], _ start: Int, _ known: Set<String>) -> (text: String, end: Int)? {
        var index = start, angles = 0, colon: Int?, end: Int?, clause: Int?, isClass = false, wantsParent = false, parent: String?
        while index < text.count {
            if let next = PreviewRemover.skipText(text, index) { index = next; continue }
            let character = text[index]
            if character == "{" { end = index; break }
            if character == "}" || character == ";" { return nil }
            if character == "<" { angles += 1 }
            if character == ">" { angles -= 1 }
            if character == ":", angles == 0, isClass, colon == nil, clause == nil { colon = index; wantsParent = true }
            if isWord(character) || character == "@" {
                let word = self.word(text, index)
                if word == "class" { isClass = true }
                if word == "where", angles == 0, clause == nil { clause = index }
                if wantsParent, word.first != "@" { parent = word; wantsParent = false }
                index += word.count
                continue
            }
            index += 1
        }
        guard isClass, let end else { return nil }
        var before = String(text[start..<(clause ?? end)]), after = String(text[(clause ?? end)...end])
        // A subclass of an observable class already has everything except its own properties.
        if parent.map(known.contains) != true {
            before += (colon == nil ? ": " : ", ") + "XphoneObservable "
            after += " public nonisolated let xphoneRegistrar = Observation.ObservationRegistrar();"
        }
        return (before + after, end + 1)
    }

    /// If the variable after `var` keeps a value, rather than working one out: where its type ends, and whether it
    /// is an optional without a value.
    private static func storedEnd(_ text: [Character], _ start: Int) -> (place: Int, isOptional: Bool)? {
        var index = start, nesting = 0, last = start
        while index < text.count, text[index] == " " { index += 1 }
        guard index < text.count, text[index] != "(" else { return nil }
        func end() -> (Int, Bool) { (last + 1, "?!".contains(text[last])) }
        while index < text.count {
            if let next = PreviewRemover.skipText(text, index) { index = next; continue }
            let character = text[index]
            if "([".contains(character) { nesting += 1 }
            if ")]".contains(character) { nesting -= 1 }
            if nesting == 0 {
                if character == "=" { return (index, false) }
                if character == ";" || character == "}" { return end() }
                if character == "{" { return ["didSet", "willSet"].contains(firstWord(text, index + 1)) ? end() : nil }
                if character.isNewline {
                    var next = index
                    while next < text.count, text[next].isWhitespace { next += 1 }
                    guard next < text.count, text[next] == "{" || text[next] == "=" else { return end() }
                }
            }
            if !character.isWhitespace { last = index }
            index += 1
        }
        return end()
    }

    private static func firstWord(_ text: [Character], _ start: Int) -> String {
        var index = start
        while index < text.count {
            if let next = PreviewRemover.skipText(text, index) { index = next; continue }
            if !text[index].isWhitespace { return word(text, index) }
            index += 1
        }
        return ""
    }

    private static func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber || character == "_" }
    private static func word(_ text: [Character], _ start: Int) -> String {
        var end = start + 1
        while end < text.count, isWord(text[end]) { end += 1 }
        return String(text[start..<end])
    }

    // MARK: @Entry

    private static let entryKeys = ["EnvironmentValues": "EnvironmentKey", "Transaction": "TransactionKey",
                                    "ContainerValues": "ContainerValueKey", "FocusedValues": "FocusedValueKey"]

    /// `@Entry var name: Type = value` becomes a key type and a property that uses it.
    private static func replaceEntries(_ source: String) -> String {
        let text = Array(source)
        var result = "", index = 0, owner = ""
        while index < text.count {
            if let next = PreviewRemover.skipText(text, index) {
                result += String(text[index..<next])
                index = next
                continue
            }
            guard text[index] == "@" || isWord(text[index]) else {
                result.append(text[index])
                index += 1
                continue
            }
            let word = self.word(text, index)
            if word == "extension" { owner = firstWord(text, index + word.count) }
            if word == "@Entry", let key = entryKeys[owner], let entry = entry(text, index + word.count, key) {
                result += entry.text
                index = entry.end
            } else {
                result += word
                index += word.count
            }
        }
        return result
    }

    private static func entry(_ text: [Character], _ start: Int, _ key: String) -> (text: String, end: Int)? {
        var index = start, access = "", nesting = 0, lines = ""
        // The words before the name, such as `public var`.
        while index < text.count {
            if text[index].isWhitespace { if text[index].isNewline { lines += "\n" }; index += 1; continue }
            let word = self.word(text, index)
            index += word.count
            if word == "var" { break }
            guard ["public", "package", "internal", "fileprivate", "private"].contains(word) else { return nil }
            access = word + " "
        }
        let name = firstWord(text, index)
        while index < text.count, text[index].isWhitespace { index += 1 }
        index += name.count

        var type = "", value: String?
        while index < text.count {
            if let next = PreviewRemover.skipText(text, index) {
                let part = String(text[index..<next])
                if value == nil { type += part } else { value! += part }
                index = next
                continue
            }
            let character = text[index]
            if nesting == 0, character == ";" || character == "}" { break }
            if nesting == 0, character.isNewline {
                var next = index
                while next < text.count, text[next].isWhitespace { next += 1 }
                let continues = next < text.count && "=.?&|+".contains(text[next])
                if !continues { break }
            }
            if "([{".contains(character) { nesting += 1 }
            if ")]}".contains(character) { nesting -= 1 }
            if nesting == 0, character == "=", value == nil { value = "" }
            else if value == nil { type.append(character) } else { value!.append(character) }
            index += 1
        }
        type = type.trimmingCharacters(in: .whitespacesAndNewlines)
        if type.hasPrefix(":") { type = String(type.dropFirst()).trimmingCharacters(in: .whitespaces) }
        let keyType = "XphoneKey_\(name)"
        if key == "FocusedValueKey" {
            // These have no default, and are always optional.
            let inner = type.hasSuffix("?") ? String(type.dropLast()) : type
            return (lines + "\(access)struct \(keyType): \(key) { \(access)typealias Value = \(inner) }; "
                + "\(access)var \(name): \(inner)? { get { self[\(keyType).self] } set { self[\(keyType).self] = newValue } }", index)
        }
        guard !type.isEmpty || value != nil else { return nil }
        let start = "\(access)struct \(keyType): \(key) { "
        // Swift 6 wants to know that a shared value is safe. For plain values it can tell.
        let isPlain = value?.range(of: #"^\s*(-?[0-9._]+|true|false|"[^"\\]*")\s*$"#, options: .regularExpression) != nil
        let holder = type.isEmpty ? "\(isPlain ? "" : "nonisolated(unsafe) ")\(access)static let defaultValue =\(value!) }; "
            : "\(access)static var defaultValue: \(type) { \(value ?? "nil") } }; "
        return (lines + start + holder + "\(access)var \(name): \(type.isEmpty ? keyType + ".Value" : type) "
            + "{ get { self[\(keyType).self] } set { self[\(keyType).self] = newValue } }", index)
    }
}
