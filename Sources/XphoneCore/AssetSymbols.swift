import Foundation

/// Writes the Swift code that Xcode would make for an asset catalog, such as `Image(.photo)` and `Color(.brand)`.
/// Colours live in this code too, because Apple's catalog format can't be written on iPhone.
enum AssetSymbols {
    static func source(images: [String], special: [String] = [], accent: String? = nil, colors: [String: AssetCatalog.Color], usedIn sources: [String], hasImageResource: Bool) -> String? {
        let text = sources.joined(separator: "\n")
        // A name that the project already declares itself would clash.
        func isUsed(_ symbol: String) -> Bool {
            text.range(of: "\\.\(symbol)\\b", options: .regularExpression) != nil
                && text.range(of: "\\b(let|var|case|func)\\s+\(symbol)\\b", options: .regularExpression) == nil
        }
        var parts: [String] = []

        let pictures = hasImageResource ? images.flatMap { name in symbols(name, dropping: "Image").filter(isUsed).map { (name, $0) } } : []
        if !pictures.isEmpty {
            parts.append("import DeveloperToolsSupport\nextension ImageResource {\n" + pictures.map { name, symbol in
                "    static let \(symbol) = ImageResource(name: \(quoted(name)), bundle: .main)\n"
            }.joined() + "}\n")
        }
        if !special.isEmpty {
            // SwiftUI looks for pictures itself, so it must be sent to UIKit for those with a dark version or only a shape.
            parts.append("""
            import SwiftUI
            import UIKit
            extension Image {
                nonisolated init(_ name: String, bundle: Bundle? = nil) {
                    let special: Set<String> = [\(special.map(quoted).joined(separator: ", "))]
                    if bundle == nil || bundle == .main, special.contains(name), let both = UIImage(named: name) {
                        self.init(uiImage: both)
                    } else {
                        self.init(name, bundle: bundle, label: Text(name))
                    }
                }
            }

            """)
            if !pictures.isEmpty {
                parts.append("extension Image {\n    nonisolated init(_ resource: ImageResource) {\n        switch resource {\n"
                    + Set(pictures.map(\.0)).sorted().map { name in
                        "        case ImageResource(name: \(quoted(name)), bundle: .main): self.init(\(quoted(name)), bundle: .main)\n"
                    }.joined() + "        default: self.init(uiImage: UIImage(resource: resource))\n        }\n    }\n}\n")
            }
        }
        if !colors.isEmpty {
            let names = colors.keys.sorted()
            func code(_ shade: AssetCatalog.Color.Shade) -> String {
                "UIColor(\(shade.isWide ? "displayP3Red" : "red"): \(shade.red), green: \(shade.green), blue: \(shade.blue), alpha: \(shade.alpha))"
            }
            let cases = names.map { name -> String in
                let color = colors[name]!
                let value = color.dark.map { "UIColor { $0.userInterfaceStyle == .dark ? \(code($0)) : \(code(color.light)) }" } ?? code(color.light)
                return "        case \(quoted(name)): return \(value)\n"
            }.joined()
            parts.append("""
            import UIKit
            import SwiftUI
            enum XphoneCatalogColors {
                nonisolated static func find(_ name: String) -> UIColor? {
                    switch name {
            \(cases)        default: return nil
                    }
                }
            }
            extension UIColor {
                @nonobjc nonisolated convenience init?(named name: String) {
                    guard let color = XphoneCatalogColors.find(name) else { return nil }
                    self.init(dynamicProvider: { color.resolvedColor(with: $0) })
                }
            }
            extension Color {
                nonisolated init(_ name: String, bundle: Bundle? = nil) {
                    self.init(uiColor: XphoneCatalogColors.find(name) ?? .clear)
                }
            }

            """)
            if let accent, colors[accent] != nil {
                parts.append("extension Color {\n    nonisolated static var accentColor: Color { Color(uiColor: XphoneCatalogColors.find(\(quoted(accent)))!) }\n}\n")
            }
            let used = names.flatMap { name in symbols(name, dropping: "Color").filter(isUsed).map { (name, $0) } }
            if !used.isEmpty {
                func list(_ type: String, _ value: (String) -> String) -> String {
                    used.map { "    nonisolated static var \($0.1): \(type) { \(value($0.0)) }\n" }.joined()
                }
                parts.append("extension UIColor {\n" + list("UIColor") { "XphoneCatalogColors.find(\(quoted($0)))!" } + "}\n"
                    + "extension Color {\n" + list("Color") { "Color(uiColor: XphoneCatalogColors.find(\(quoted($0)))!)" } + "}\n"
                    + "extension ShapeStyle where Self == Color {\n" + list("Color") { "Color(uiColor: XphoneCatalogColors.find(\(quoted($0)))!)" } + "}\n"
                    // Lets `UIColor(resource: .brand)` work.
                    + "extension UIColor {\n    nonisolated convenience init(resource color: XphoneColorName) { self.init(named: color.name)! }\n}\n"
                    + "struct XphoneColorName: Sendable {\n    let name: String\n"
                    + used.map { "    nonisolated static let \($0.1) = XphoneColorName(name: \(quoted($0.0)))\n" }.joined() + "}\n")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// `brand-dark` becomes `brandDark`. Xcode also drops a last word that repeats the kind.
    static func symbols(_ name: String, dropping suffix: String) -> [String] {
        let words = name.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        guard let first = words.first, !(first.first?.isNumber ?? true) else { return [] }
        // Only the leading capitals change: `URLIcon` becomes `urlIcon`.
        var start = first.prefix { $0.isUppercase }
        if start.count > 1, start.count < first.count { start = start.dropLast() }
        let full = start.lowercased() + first.dropFirst(start.count) + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        let short = full.hasSuffix(suffix) && full.count > suffix.count ? String(full.dropLast(suffix.count)) : nil
        return [full, short].compactMap { $0 }
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
