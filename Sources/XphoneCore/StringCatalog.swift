import Foundation

/// Turns Xcode's string catalogs into the older `.strings` and `.stringsdict` files, which need no compiling.
enum StringCatalog {
    private struct Catalog: Decodable {
        struct Entry: Decodable { let localizations: [String: Localization]? }
        let strings: [String: Entry]
    }
    /// One text, or one for each number form or device.
    private final class Localization: Decodable {
        struct Unit: Decodable { let value: String }
        struct Variations: Decodable { let plural: [String: Localization]?, device: [String: Localization]? }
        struct Substitution: Decodable { let argNum: Int?, formatSpecifier: String?, variations: Variations? }
        let stringUnit: Unit?, variations: Variations?, substitutions: [String: Substitution]?

        /// The version for an iPhone.
        var here: Localization { variations?.device.flatMap { $0["iphone"] ?? $0["other"] }?.here ?? self }
        var text: String? { here.stringUnit?.value }
    }

    /// The files for a catalog, by their place in the app.
    static func files(_ data: Data, table: String) throws -> [String: Data] {
        var texts: [String: [String: String]] = [:], forms: [String: [String: Any]] = [:]
        for (key, entry) in try JSONDecoder().decode(Catalog.self, from: data).strings {
            for (language, localization) in entry.localizations ?? [:] {
                // The language names a folder in the app.
                guard language.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { continue }
                let localization = localization.here
                if let plural = localization.variations?.plural?.compactMapValues(\.text), let sample = plural["other"] ?? plural.values.first {
                    // The number that decides is the first whole number in the text.
                    let found = specifiers(sample), index = found.firstIndex { !"@fFeEgG".contains($0.last!) } ?? 0
                    let mark = index == 0 ? "%#@value@" : "%\(index + 1)$#@value@"
                    forms[language, default: [:]][key] = ["NSStringLocalizedFormatKey": mark, "value": rule(plural, found.isEmpty ? "lld" : found[index])]
                } else if let value = localization.stringUnit?.value {
                    guard let parts = localization.substitutions, !parts.isEmpty else {
                        texts[language, default: [:]][key] = value
                        continue
                    }
                    var group: [String: Any] = [:], format = value
                    for (name, part) in parts {
                        let kind = part.formatSpecifier ?? "lld", place = part.argNum.map { "\($0)$" } ?? ""
                        let plural = (part.variations?.plural ?? [:]).compactMapValues(\.text)
                            .mapValues { $0.replacingOccurrences(of: "%arg", with: "%\(place)\(kind)") }
                        group[name] = rule(plural, kind)
                        format = format.replacingOccurrences(of: "%#@\(name)@", with: "%\(place)#@\(name)@")
                    }
                    group["NSStringLocalizedFormatKey"] = format
                    forms[language, default: [:]][key] = group
                }
            }
        }
        var result: [String: Data] = [:]
        for (language, table_) in texts {
            result["\(language).lproj/\(table).strings"] = try PropertyListSerialization.data(fromPropertyList: table_, format: .xml, options: 0)
        }
        for (language, table_) in forms {
            result["\(language).lproj/\(table).stringsdict"] = try PropertyListSerialization.data(fromPropertyList: table_, format: .xml, options: 0)
        }
        return result
    }

    private static func rule(_ plural: [String: String], _ kind: String) -> [String: String] {
        plural.merging(["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": kind]) { $1 }
    }

    /// The kinds of the values in a format, such as `lld` and `@`, in the order of the values.
    static func specifiers(_ text: String) -> [String] {
        let expression = try! NSRegularExpression(pattern: "%(?:([0-9]+)\\$)?[-+ 0#]*[0-9]*(?:\\.[0-9]+)?((?:hh|h|ll|l|q|z|t|j)?[@diuoxXfFeEgGcs])")
        let content = text.replacingOccurrences(of: "%%", with: "  ") as NSString
        let found = expression.matches(in: content as String, range: NSRange(location: 0, length: content.length)).enumerated().map { index, match in
            (match.range(at: 1).location == NSNotFound ? index + 1 : Int(content.substring(with: match.range(at: 1))) ?? 1, content.substring(with: match.range(at: 2)))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
