import Foundation

/// The lines that differ between two versions of a text, with a few lines around them.
public struct TextDiff: Equatable, Sendable {
    public enum Kind: Sendable { case same, added, removed, gap }
    public struct Line: Equatable, Sendable, Identifiable {
        public let id: Int, kind: Kind, text: String
        /// Line numbers in the old and the new version.
        public let old: Int?, new: Int?
    }

    public private(set) var lines: [Line] = []
    public private(set) var added = 0, removed = 0
    /// The versions differ, but not in a way that lines can show.
    public let isOnlyInvisible: Bool

    /// Above this many changed lines on both sides, the whole part counts as replaced, because comparing would take too long.
    private static let limit = 5000

    public init(from old: String, to new: String, around: Int = 3) {
        // By bytes, because Swift takes "\r\n" as one character.
        func split(_ text: String) -> [String] {
            var lines = Array(text.utf8).split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            if lines.last == "" { lines.removeLast() }
            return lines
        }
        let a = split(old), b = split(new)
        var start = 0, end = 0
        while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
        while end < min(a.count, b.count) - start, a[a.count - 1 - end] == b[b.count - 1 - end] { end += 1 }
        let oldMiddle = a[start..<(a.count - end)], newMiddle = b[start..<(b.count - end)]
        var gone = Set(oldMiddle.indices), come = Set(newMiddle.indices)
        if min(gone.count, come.count) <= Self.limit, max(gone.count, come.count) <= Self.limit * 10 {
            let difference = Array(newMiddle).difference(from: Array(oldMiddle))
            gone = Set(difference.removals.map { if case .remove(let offset, _, _) = $0 { return offset + start } else { return -1 } })
            come = Set(difference.insertions.map { if case .insert(let offset, _, _) = $0 { return offset + start } else { return -1 } })
        }
        (added, removed) = (come.count, gone.count)
        isOnlyInvisible = added + removed == 0 && !old.utf8.elementsEqual(new.utf8)

        var all: [Line] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, gone.contains(i) {
                all.append(Line(id: all.count, kind: .removed, text: a[i], old: i + 1, new: nil))
                i += 1
            } else if j < b.count, come.contains(j) {
                all.append(Line(id: all.count, kind: .added, text: b[j], old: nil, new: j + 1))
                j += 1
            } else {
                all.append(Line(id: all.count, kind: .same, text: b[j], old: i + 1, new: j + 1))
                i += 1
                j += 1
            }
        }
        // Keeps the lines near a change, with one mark for each part left out.
        var near = [Bool](repeating: false, count: all.count)
        for line in all where line.kind != .same {
            for index in max(0, line.id - around)...min(all.count - 1, line.id + around) { near[index] = true }
        }
        for line in all {
            if near[line.id] { lines.append(line) }
            else if !lines.isEmpty, lines.last?.kind != .gap { lines.append(Line(id: line.id, kind: .gap, text: "", old: nil, new: nil)) }
        }
        if lines.last?.kind == .gap { lines.removeLast() }
    }

    /// The change that a line belongs to: all the added and removed lines that follow each other.
    public func change(of line: Line) -> [Line] {
        guard let place = lines.firstIndex(of: line), [.added, .removed].contains(line.kind) else { return [] }
        func isPart(_ line: Line) -> Bool { line.kind == .added || line.kind == .removed }
        let start = lines[..<place].lastIndex { !isPart($0) }.map { $0 + 1 } ?? 0
        let end = lines[place...].firstIndex { !isPart($0) } ?? lines.count
        return Array(lines[start..<end])
    }

    /// The first line of each change.
    public var changeStarts: Set<Int> {
        var result: Set<Int> = [], isInside = false
        for line in lines {
            let isPart = line.kind == .added || line.kind == .removed
            if isPart, !isInside { result.insert(line.id) }
            isInside = isPart
        }
        return result
    }

    /// The new version of a text, with one change taken back.
    static func undoing(_ change: [Line], from old: String, to new: String) -> String {
        func split(_ text: String) -> [String] {
            Array(text.utf8).split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        }
        let gone = Set(change.compactMap(\.new)), back = change.filter { $0.kind == .removed }.map(\.text)
        var a = split(old), b = split(new)
        let oldEnds = a.last == "", newEnds = b.last == ""
        if oldEnds { a.removeLast() }
        if newEnds { b.removeLast() }
        // Old lines go in front of the first line that stays after the change.
        let shared = change.compactMap(\.old).max().map { $0 - 1 }
        var result: [String] = [], isDone = false
        let start = gone.min().map { $0 - 1 } ?? Self.place(after: shared ?? 0, change, a, b)
        for index in 0...b.count {
            if index == start, !isDone { result += back; isDone = true }
            if index < b.count, !gone.contains(index + 1) { result.append(b[index]) }
        }
        let touchesEnd = start + gone.count >= b.count
        guard !result.isEmpty else { return "" }
        return result.joined(separator: "\n") + ((touchesEnd ? oldEnds : newEnds) ? "\n" : "")
    }

    /// Where lines that were only removed belong in the new text.
    private static func place(after last: Int, _ change: [Line], _ a: [String], _ b: [String]) -> Int {
        // Every line after the change is in both texts or changed itself, so counting from a full comparison is exact.
        let all = TextDiff(from: a.joined(separator: "\n"), to: b.joined(separator: "\n"), around: max(a.count, b.count) + 1).lines
        guard let index = all.firstIndex(where: { $0.old == last + 1 && $0.kind == .removed }) else { return b.count }
        return all[(index + 1)...].first { $0.new != nil }?.new.map { $0 - 1 } ?? b.count
    }

    /// For the terminal.
    public var text: String {
        if isOnlyInvisible { return "Only line ends or invisible characters changed.\n" }
        return lines.map { line in
            switch line.kind {
            case .same: return "  \(line.text)\n"
            case .added: return "+ \(line.text)\n"
            case .removed: return "- \(line.text)\n"
            case .gap: return "...\n"
            }
        }.joined()
    }
}
