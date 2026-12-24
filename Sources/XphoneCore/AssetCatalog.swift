import Foundation

/// Copies the pictures out of an asset catalog. Apple's compiler for catalogs doesn't run on iPhone, but iOS also
/// finds pictures that are plain files in the app, under the same names.
struct AssetCatalog {
    /// Pictures, with the file names that iOS looks for.
    private(set) var images: [Project.Resource] = []
    /// The largest app icon picture.
    private(set) var icon: URL?
    private(set) var imageNames: [String] = []
    private(set) var colors: [String: Color] = [:]
    private(set) var skipped: [String] = []

    /// Red, green, blue and opacity from 0 to 1. Wide colours use the Display P3 range.
    struct Color: Equatable, Sendable {
        struct Shade: Equatable, Sendable { var red, green, blue, alpha: Double; var isWide = false }
        var light: Shade, dark: Shade?
    }

    private struct ColorContents: Decodable {
        struct Item: Decodable {
            struct Value: Decodable {
                let components: [String: String]?
                let space: String?
                enum CodingKeys: String, CodingKey { case components, space = "color-space" }
            }
            let color: Value?, idiom: String?, appearances: [[String: String]]?
        }
        let colors: [Item]?
    }

    private struct Contents: Decodable {
        struct Item: Decodable {
            let filename: String?, scale: String?, size: String?, idiom: String?
            let appearances: [[String: String]]?
        }
        let images: [Item]?
    }

    init(_ catalog: URL) throws { try scan(catalog) }

    private mutating func scan(_ folder: URL) throws {
        let children = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        for child in children.sorted(by: { $0.path < $1.path })
        where try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            let name = child.deletingPathExtension().lastPathComponent
            switch child.pathExtension {
            case "": try scan(child)
            case "imageset": addImages(child, name)
            case "appiconset":
                let items = Self.items(child).filter { $0.appearances == nil }
                let best = items.max { Self.pixels($0) < Self.pixels($1) }
                if let file = best?.filename { icon = child.appendingPathComponent(file) }
            case "colorset":
                if let color = Self.color(child) { colors[name] = color }
                // An empty accent colour is in every new Xcode project, so it isn't worth a warning.
                else if name != "AccentColor" { skipped.append(child.lastPathComponent) }
            default: skipped.append(child.lastPathComponent)
            }
        }
    }

    private mutating func addImages(_ folder: URL, _ name: String) {
        let items = Self.items(folder).filter { $0.appearances == nil && ["universal", "iphone", nil].contains($0.idiom) }
        var added = false
        for item in items {
            guard let file = item.filename else { continue }
            let source = folder.appendingPathComponent(file)
            guard ["png", "jpg", "jpeg"].contains(source.pathExtension.lowercased()) else { continue }
            let scale = item.scale == nil || item.scale == "1x" ? "" : "@" + item.scale!
            // iOS finds pictures by name without an extension only when they are PNGs.
            let path = "\(name)\(scale).png"
            if !images.contains(where: { $0.path == path }) {
                images.append(Project.Resource(source: source, path: path))
                added = true
            }
        }
        if added { imageNames.append(name) } else { skipped.append(folder.lastPathComponent) }
    }

    private static func color(_ folder: URL) -> Color? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("Contents.json")),
              let items = (try? JSONDecoder().decode(ColorContents.self, from: data))?.colors else { return nil }
        func shade(_ item: ColorContents.Item) -> Color.Shade? {
            guard let parts = item.color?.components else { return nil }
            func number(_ name: String) -> Double? {
                guard let text = parts[name] else { return nil }
                if text.hasPrefix("0x") { return Int(text.dropFirst(2), radix: 16).map { Double($0) / 255 } }
                // Whole numbers are 0 to 255, and numbers with a point are 0 to 1.
                return Double(text).map { text.contains(".") ? $0 : $0 / 255 }
            }
            let alpha = parts["alpha"].flatMap(Double.init) ?? 1, isWide = item.color?.space == "display-p3"
            if let white = number("white") { return .init(red: white, green: white, blue: white, alpha: alpha, isWide: isWide) }
            guard let red = number("red"), let green = number("green"), let blue = number("blue") else { return nil }
            return .init(red: red, green: green, blue: blue, alpha: alpha, isWide: isWide)
        }
        let usable = items.filter { ["universal", "iphone", nil].contains($0.idiom) }
        guard let light = usable.first(where: { $0.appearances == nil }).flatMap(shade) else { return nil }
        let dark = usable.first { $0.appearances?.count == 1 && $0.appearances?[0]["value"] == "dark" }
        return Color(light: light, dark: dark.flatMap(shade))
    }

    private static func items(_ folder: URL) -> [Contents.Item] {
        let data = (try? Data(contentsOf: folder.appendingPathComponent("Contents.json"))) ?? Data()
        let items = (try? JSONDecoder().decode(Contents.self, from: data))?.images ?? []
        return items.filter { item in
            item.filename.map { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } ?? false
        }
    }

    private static func pixels(_ item: Contents.Item) -> Double {
        let side = item.size.flatMap { Double($0.prefix { $0 != "x" }) } ?? 0
        return side * (item.scale.flatMap { Double($0.dropLast()) } ?? 1)
    }
}
