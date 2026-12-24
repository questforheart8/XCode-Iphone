import Foundation

/// One value of a property list, such as an Info.plist, in a form that a screen can show and change.
public indirect enum PlistValue: Equatable, Sendable {
    case text(String), flag(Bool), whole(Int), decimal(Double), date(Date), data(Data)
    case list([PlistValue]), group([String: PlistValue])

    public init?(_ value: Any) {
        if let text = value as? String { self = .text(text) }
        else if let date = value as? Date { self = .date(date) }
        else if let data = value as? Data { self = .data(data) }
        else if let items = value as? [Any] { self = .list(items.compactMap(PlistValue.init)) }
        else if let group = value as? [String: Any] { self = .group(group.compactMapValues(PlistValue.init)) }
        else if let number = value as? NSNumber {
            // Yes and no are numbers too, of the smallest kind.
            switch String(cString: number.objCType) {
            case "c", "B": self = .flag(number.boolValue)
            case "d", "f": self = .decimal(number.doubleValue)
            default: self = .whole(number.intValue)
            }
        } else { return nil }
    }

    public var value: Any {
        switch self {
        case .text(let text): return text
        case .flag(let flag): return flag
        case .whole(let number): return number
        case .decimal(let number): return number
        case .date(let date): return date
        case .data(let data): return data
        case .list(let items): return items.map(\.value)
        case .group(let group): return group.mapValues(\.value)
        }
    }

    /// Reads a property list file. Nil if it holds something else than named values.
    public static func read(_ data: Data) throws -> PlistValue? {
        let value = PlistValue(try PropertyListSerialization.propertyList(from: data, format: nil))
        if case .group? = value { return value }
        return nil
    }

    public func file() throws -> Data { try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) }

    /// The kinds a person can choose for a new value, with an empty one of each.
    public static let kinds: [(name: String, empty: PlistValue)] = [
        ("Text", .text("")), ("Yes or no", .flag(true)), ("Number", .whole(0)), ("List", .list([])), ("Group", .group([:])),
    ]
}
