import Foundation

/// Copies the pictures out of an asset catalog. Apple's compiler for catalogs doesn't run on iPhone, but iOS also
/// finds pictures that are plain files in the app, under the same names.
public struct AssetCatalog {
    /// Pictures, with the file names that iOS looks for.
    private(set) var images: [Project.Resource] = []
    /// Pictures of a kind that iOS can't find by name, which the build turns into PNGs.
    private(set) var drawings: [Project.Drawing] = []
    /// The pictures that also have a version for Dark Mode.
    private(set) var darkNames: [String] = []
    /// The largest app icon picture.
    private(set) var icon: URL?
    private(set) var imageNames: [String] = []
    private(set) var colors: [String: Color] = [:]
    private(set) var skipped: [String] = []
    /// Pictures that only give a shape, which iOS fills with the current colour.
    private(set) var templateNames: [String] = []
    /// Why some SVGs can't be drawn.
    private(set) var problems: [String] = []

    /// Red, green, blue and opacity from 0 to 1. Wide colours use the Display P3 range.
    public struct Color: Equatable, Sendable {
        public struct Shade: Equatable, Sendable {
            public var red, green, blue, alpha: Double, isWide = false
            public init(red: Double, green: Double, blue: Double, alpha: Double, isWide: Bool = false) {
                (self.red, self.green, self.blue, self.alpha, self.isWide) = (red, green, blue, alpha, isWide)
            }
        }
        public var light: Shade, dark: Shade?
        public init(light: Shade, dark: Shade? = nil) { (self.light, self.dark) = (light, dark) }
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
        struct Properties: Decodable {
            let intent: String?
            enum CodingKeys: String, CodingKey { case intent = "template-rendering-intent" }
        }
        let images: [Item]?, properties: Properties?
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
        let items = Self.items(folder).filter { ["universal", "iphone", nil].contains($0.idiom) }
        let before = problems.count
        guard add(items.filter { $0.appearances == nil }, folder, name) else {
            if problems.count == before { skipped.append(folder.lastPathComponent) }
            return
        }
        imageNames.append(name)
        if Self.contents(folder)?.properties?.intent == "template" { templateNames.append(name) }
        let dark = items.filter { $0.appearances?.count == 1 && $0.appearances?[0]["value"] == "dark" }
        if add(dark, folder, name + AppSupport.darkMark) { darkNames.append(name) }
    }

    private mutating func add(_ items: [Contents.Item], _ folder: URL, _ name: String) -> Bool {
        var added = false
        for item in items {
            guard let file = item.filename else { continue }
            let source = folder.appendingPathComponent(file)
            let scale = item.scale == nil || item.scale == "1x" ? "" : "@" + item.scale!
            // iOS finds pictures by name without an extension only when they are PNGs.
            let path = "\(name)\(scale).png"
            switch source.pathExtension.lowercased() {
            case "png", "jpg", "jpeg":
                guard !images.contains(where: { $0.path == path }) else { continue }
                images.append(Project.Resource(source: source, path: path))
            case "heic", "webp": drawings.append(.init(source: source, path: path, scale: nil))
            case "pdf", "svg":
                if source.pathExtension.lowercased() == "svg" {
                    do { _ = try SVG(Data(contentsOf: source)).pdf() } catch {
                        problems.append("\(folder.lastPathComponent) was left out: \(error.localizedDescription).")
                        continue
                    }
                }
                // Drawings without a fixed size are made in the sizes that iPhones and iPads use.
                let scales = item.scale.flatMap { Int($0.dropLast()) }.map { [$0] } ?? [2, 3]
                drawings += scales.map { .init(source: source, path: name + ($0 == 1 ? "" : "@\($0)x") + ".png", scale: $0) }
            default: continue
            }
            added = true
        }
        return added
    }

    static func color(_ folder: URL) -> Color? {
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

    private static func contents(_ folder: URL) -> Contents? {
        (try? Data(contentsOf: folder.appendingPathComponent("Contents.json"))).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) }
    }

    private static func items(_ folder: URL) -> [Contents.Item] {
        (contents(folder)?.images ?? []).filter { item in
            // Pictures lie beside this file. Anything else would lead out of the catalog.
            guard let name = item.filename, !name.contains("/"), [nil, "1x", "2x", "3x"].contains(item.scale) else { return false }
            let file = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: file.path) && (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil
        }
    }

    private static func pixels(_ item: Contents.Item) -> Double {
        let side = item.size.flatMap { Double($0.prefix { $0 != "x" }) } ?? 0
        return side * (item.scale.flatMap { Double($0.dropLast()) } ?? 1)
    }
}
