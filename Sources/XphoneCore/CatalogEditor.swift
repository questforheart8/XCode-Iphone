import Foundation

/// Changes an asset catalog the way Xcode's own editor does. Whatever it doesn't know in a `Contents.json` stays there.
public struct CatalogEditor: Sendable {
    public enum Kind: Equatable, Sendable { case picture, color, icon, other(String) }
    public struct Item: Identifiable, Hashable, Sendable {
        public let folder: URL
        public var id: URL { folder }
        public var name: String { folder.deletingPathExtension().lastPathComponent }
        public var kind: Kind {
            switch folder.pathExtension {
            case "imageset": return .picture
            case "colorset": return .color
            case "appiconset": return .icon
            default: return .other(folder.pathExtension)
            }
        }
    }
    public enum CatalogError: Error, LocalizedError {
        case unreadable(String), noPicture(String), badName(String), exists(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "The Contents.json of \(name) can't be read."
            case .noPicture(let name): return "\(name) isn't a picture that a catalog can hold. PNG, JPEG, HEIC, WebP, PDF and SVG work."
            case .badName(let name): return "\"\(name)\" can't be a name in a catalog."
            case .exists(let name): return "The catalog already has something called \(name)."
            }
        }
    }
    private typealias Object = [String: Any]
    static let pictureTypes = ["png", "jpg", "jpeg", "heic", "webp", "pdf", "svg"]

    public let catalog: URL
    public init(_ catalog: URL) { self.catalog = catalog }

    /// Everything in the catalog, also what is in groups.
    public func items() throws -> [Item] {
        func scan(_ folder: URL) throws -> [Item] {
            let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            return try children.filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
                .flatMap { $0.pathExtension.isEmpty ? try scan($0) : [Item(folder: $0)] }
        }
        return try scan(catalog).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Reading

    private static func list(_ item: Item) -> String { item.kind == .color ? "colors" : "images" }

    private func contents(_ item: Item) throws -> Object {
        guard let object = try? JSONSerialization.jsonObject(with: Data(contentsOf: item.folder.appendingPathComponent("Contents.json"))) as? Object else {
            throw CatalogError.unreadable(item.folder.lastPathComponent)
        }
        return object
    }

    private func save(_ contents: Object, _ item: Item) throws {
        try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: item.folder.appendingPathComponent("Contents.json"), options: .atomic)
    }

    /// Whether an entry is the plain or the Dark Mode one that an iPhone uses.
    private static func fits(_ entry: Object, isDark: Bool) -> Bool {
        guard ["universal", "iphone", nil].contains(entry["idiom"] as? String) else { return false }
        let looks = entry["appearances"] as? [[String: String]] ?? []
        return isDark ? looks.count == 1 && looks[0]["value"] == "dark" : looks.isEmpty
    }

    /// The sharpest file for one look.
    public func picture(of item: Item, isDark: Bool) -> URL? {
        let entries = ((try? contents(item))?[Self.list(item)] as? [Object] ?? []).filter { $0["filename"] is String }
        // Icons have many sizes, and the biggest shows best.
        func size(_ entry: Object) -> Double {
            (Double((entry["size"] as? String ?? "1").prefix { $0 != "x" }) ?? 1) * (Double((entry["scale"] as? String ?? "1x").dropLast()) ?? 1)
        }
        let usable = entries.filter { Self.fits($0, isDark: isDark) }
        let best = (usable.isEmpty && item.kind == .icon && !isDark ? entries : usable).max { size($0) < size($1) }
        guard let name = best?["filename"] as? String, !name.contains("/") else { return nil }
        let file = item.folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    public func color(of item: Item) -> AssetCatalog.Color? { AssetCatalog.color(item.folder) }

    public func isTemplate(_ item: Item) -> Bool {
        ((try? contents(item))?["properties"] as? Object)?["template-rendering-intent"] as? String == "template"
    }

    // MARK: Changing

    private func make(_ name: String, _ ending: String, in group: URL?) throws -> Item {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, !clean.contains("/"), !clean.hasPrefix(".") else { throw CatalogError.badName(name) }
        let item = Item(folder: (group ?? catalog).appendingPathComponent(clean + "." + ending))
        // iOS finds pictures by name alone, so the name must be free in all groups. Letters in another case are the same file.
        guard try !items().contains(where: { $0.name.lowercased() == clean.lowercased() && $0.kind == item.kind }) else { throw CatalogError.exists(clean) }
        return item
    }

    private func create(_ item: Item) throws {
        try FileManager.default.createDirectory(at: item.folder, withIntermediateDirectories: false)
        try save([Self.list(item): [Any](), "info": ["author": "xcode", "version": 1]], item)
    }

    /// Adds a picture under its file's name, or another.
    @discardableResult public func addPicture(_ file: URL, name: String? = nil) throws -> Item {
        let item = try make(name ?? file.deletingPathExtension().lastPathComponent, "imageset", in: nil)
        try Self.check(file)
        try create(item)
        do { try setPicture(file, of: item, isDark: false) } catch {
            try? FileManager.default.removeItem(at: item.folder)
            throw error
        }
        return item
    }

    @discardableResult public func addColor(_ name: String, _ color: AssetCatalog.Color) throws -> Item {
        let item = try make(name, "colorset", in: nil)
        try create(item)
        try setColor(color, of: item)
        return item
    }

    private static func check(_ file: URL) throws {
        guard pictureTypes.contains(file.pathExtension.lowercased()) else { throw CatalogError.noPicture(file.lastPathComponent) }
        if file.pathExtension.lowercased() == "svg" { _ = try SVG(Data(contentsOf: file)).pdf() }
    }

    /// Puts one picture in place of all sizes of a look, or takes the look away.
    public func setPicture(_ file: URL?, of item: Item, isDark: Bool) throws {
        var contents = try contents(item)
        if let file { try Self.check(file) }
        let all = contents["images"] as? [Object] ?? []
        var rest = all.filter { !Self.fits($0, isDark: isDark) }
        func names(_ entries: [Object]) -> Set<String> { Set(entries.compactMap { $0["filename"] as? String }) }
        if let file {
            // The new file may have the name of one that stays.
            let base = file.deletingPathExtension().lastPathComponent, ending = file.pathExtension
            var name = file.lastPathComponent, number = 2
            while names(all).contains(name) || FileManager.default.fileExists(atPath: item.folder.appendingPathComponent(name).path) {
                name = "\(base) \(number).\(ending)"
                number += 1
            }
            try FileManager.default.copyItem(at: file, to: item.folder.appendingPathComponent(name))
            var entry: Object = ["filename": name, "idiom": "universal"]
            if isDark { entry["appearances"] = [["appearance": "luminosity", "value": "dark"]] }
            rest.insert(entry, at: isDark ? rest.count : 0)
        }
        contents["images"] = rest
        try save(contents, item)
        for name in names(all).subtracting(names(rest)) where !name.contains("/") { try? FileManager.default.removeItem(at: item.folder.appendingPathComponent(name)) }
    }

    public func setColor(_ color: AssetCatalog.Color, of item: Item) throws {
        var contents = try contents(item)
        func entry(_ shade: AssetCatalog.Color.Shade, isDark: Bool) -> Object {
            func text(_ value: Double) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value) }
            var result: Object = ["idiom": "universal", "color": ["color-space": shade.isWide ? "display-p3" : "srgb", "components": [
                "red": text(shade.red), "green": text(shade.green), "blue": text(shade.blue), "alpha": text(shade.alpha)]] as Object]
            if isDark { result["appearances"] = [["appearance": "luminosity", "value": "dark"]] }
            return result
        }
        let rest = (contents["colors"] as? [Object] ?? []).filter { !Self.fits($0, isDark: false) && !Self.fits($0, isDark: true) }
        contents["colors"] = [entry(color.light, isDark: false)] + (color.dark.map { [entry($0, isDark: true)] } ?? []) + rest
        try save(contents, item)
    }

    /// Whether a picture only gives a shape, which takes the colour of the text or button it is in.
    public func setTemplate(_ isTemplate: Bool, of item: Item) throws {
        var contents = try contents(item), properties = contents["properties"] as? Object ?? [:]
        properties["template-rendering-intent"] = isTemplate ? "template" : nil
        contents["properties"] = properties.isEmpty ? nil : properties
        try save(contents, item)
    }

    @discardableResult public func rename(_ item: Item, to name: String) throws -> Item {
        guard name.trimmingCharacters(in: .whitespaces) != item.name else { return item }
        let isOnlyCase = name.lowercased() == item.name.lowercased()
        let new = isOnlyCase ? Item(folder: item.folder.deletingLastPathComponent().appendingPathComponent(name + "." + item.folder.pathExtension))
            : try make(name, item.folder.pathExtension, in: item.folder.deletingLastPathComponent())
        try FileManager.default.moveItem(at: item.folder, to: new.folder)
        return new
    }

    public func delete(_ item: Item) throws { try FileManager.default.removeItem(at: item.folder) }
}
