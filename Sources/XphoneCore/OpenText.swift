import Foundation

/// The text of an open file, and what is known about the file itself. It never lets one replace the other unasked.
public struct OpenText: Equatable, Sendable {
    public var text = ""
    /// The file's contents when the editor last read or wrote it.
    public private(set) var saved = ""
    /// Set when the file got other contents while there was unsaved text here.
    public private(set) var other: String?

    public init() {}

    /// Takes over what the file holds now, unless that would lose text. Gives whether `text` changed.
    public mutating func found(_ file: String) -> Bool {
        if text == saved || text == file {
            defer { (text, saved, other) = (file, file, nil) }
            return text != file
        }
        // What the file holds now is new, and so is the text here.
        other = file == saved ? nil : file
        return false
    }

    /// Whether the text should be written over a file that now holds `file`.
    public mutating func shouldWrite(over file: String) -> Bool {
        _ = found(file)
        return text != saved && other == nil
    }

    public mutating func didWrite() { (saved, other) = (text, nil) }

    /// The next write replaces the file's other contents.
    public mutating func keepMine() { if let other { (saved, self.other) = (other, nil) } }
    public mutating func takeFile() { if let other { (text, saved, self.other) = (other, other, nil) } }
}

/// Keeps marks beside the right lines while a text is edited.
public enum LineMarks {
    /// Where lines went, counted from 1. Lines that are gone are left out.
    public static func moved(_ lines: Set<Int>, from old: String, to new: String) -> [Int: Int] {
        let before = old.utf8.split(separator: 10, omittingEmptySubsequences: false), after = new.utf8.split(separator: 10, omittingEmptySubsequences: false)
        let most = min(before.count, after.count)
        var top = 0, bottom = 0
        while top < most, before[top].elementsEqual(after[top]) { top += 1 }
        while bottom < most - top, before[before.count - 1 - bottom].elementsEqual(after[after.count - 1 - bottom]) { bottom += 1 }
        var result: [Int: Int] = [:]
        for line in lines {
            if line <= top { result[line] = line }
            else if line > before.count - bottom, old != "" { result[line] = line + after.count - before.count }
            else if line <= after.count - bottom { result[line] = line }
        }
        return result
    }
}
