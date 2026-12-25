import Foundation

/// Draws the icons that Apple's Icon Composer makes. The layers keep their places, colours and opacity, but the icon is
/// flat: Apple's glass effect is made by iOS from a file that only Apple's own tool can write.
public struct IconComposer {
    typealias Object = [String: Any]
    private static let side = 1024.0
    private let folder: URL, icon: Object

    public init(_ folder: URL) throws {
        self.folder = folder
        guard let icon = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("icon.json"))) as? Object else {
            throw SVG.Unsupported(what: "an unknown form of icon.json")
        }
        self.icon = icon
    }

    /// The icon as a square PDF of 1024 points.
    public func pdf() throws -> Data {
        let file = PDFFile(), page = PDFCanvas(file), side = Self.side
        try fill(Self.value("fill", icon), on: page)
        // The first group and the first layer are in front.
        for group in (icon["groups"] as? [Object] ?? []).reversed() where Self.value("hidden", group) as? Bool != true {
            let opacity = Self.number(Self.value("opacity", group)) ?? 1, place = Self.place(group)
            func layers(_ canvas: PDFCanvas) throws {
                for layer in (group["layers"] as? [Object] ?? []).reversed() where Self.value("hidden", layer) as? Bool != true {
                    try draw(layer, on: canvas, place)
                }
            }
            if opacity < 1 { try page.group(opacity: opacity, layers) } else { try layers(page) }
        }
        return file.finish(page, width: side, height: side)
    }

    /// The value for a normal icon, without the changes for Dark Mode or tinted icons.
    private static func value(_ name: String, _ object: Object) -> Any? {
        if let value = object[name] { return value }
        let special = object[name + "-specializations"] as? [Object] ?? []
        return special.first { $0["appearance"] == nil && [nil, "square"].contains($0["idiom"] as? String) }?["value"]
    }
    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    /// Where a group or a layer sits. Its centre stays the icon's centre unless it was moved.
    private static func place(_ object: Object) -> Matrix {
        let position = value("position", object) as? Object ?? [:], scale = number(position["scale"]) ?? 1
        let move = (position["translation-in-points"] as? [Any] ?? []).compactMap(number), middle = side / 2
        return Matrix(e: -middle, f: -middle).then(Matrix(a: scale, d: scale)).then(Matrix(e: middle + (move.first ?? 0), f: middle + (move.count > 1 ? move[1] : 0)))
    }

    private func draw(_ layer: Object, on canvas: PDFCanvas, _ group: Matrix) throws {
        guard let name = Self.value("image-name", layer) as? String, !name.contains("/") else { return }
        let source = folder.appendingPathComponent("Assets").appendingPathComponent(name)
        guard let data = try? Data(contentsOf: source) else { throw FileScope.ScopeError.missing("\(folder.lastPathComponent)/Assets/\(name)") }
        // From the icon's coordinates, with y going down, to the page's.
        let place = Self.place(layer).then(group).then(Matrix(d: -1, f: Self.side)), own = Self.value("fill", layer)
        let picture: (width: Double, height: Double, draw: (PDFCanvas, Matrix) throws -> Void)
        if source.pathExtension.lowercased() == "svg" {
            let svg = try SVG(data)
            picture = (svg.width, svg.height, { try svg.draw(on: $0, $1) })
        } else {
            guard let size = PNGPicture(data).map({ ($0.width, $0.height) }) ?? PDFCanvas.jpegSize(data).map({ ($0.0, $0.1) }) else { throw BuildError.unreadablePicture(name) }
            let (width, height) = (Double(size.0), Double(size.1))
            picture = (width, height, { canvas, matrix in
                canvas.add("q")
                // Pictures in a PDF stand on their head.
                canvas.add(Matrix(a: width, d: -height, f: height).then(matrix).text + " cm")
                _ = canvas.image(data)
                canvas.add("Q")
            })
        }
        let middle = Matrix(e: (Self.side - picture.width) / 2, f: (Self.side - picture.height) / 2).then(place)
        let opacity = Self.number(Self.value("opacity", layer)) ?? 1
        if try Self.colors(own) != nil {
            // The layer is only a shape for its colour.
            let shape = PDFCanvas(canvas.file)
            try picture.draw(shape, middle)
            try canvas.group(opacity: opacity, mask: (shape.form(), true)) { try fill(own, on: $0) }
        } else if opacity < 1 { try canvas.group(opacity: opacity) { try picture.draw($0, middle) } } else { try picture.draw(canvas, middle) }
    }

    // MARK: Colours

    /// One colour, or a gradient from the first to the second. Nil if there is nothing to paint.
    private static func colors(_ fill: Any?) throws -> (colors: [SVG.Color], line: [Double])? {
        let line = [0.5, 0, 0.5, 1]
        if let name = fill as? String {
            switch name {
            case "none", "automatic": return nil
            case "system-light": return ([SVG.Color(red: 1, green: 1, blue: 1), SVG.Color(red: 0.93, green: 0.93, blue: 0.94)], line)
            case "system-dark": return ([SVG.Color(red: 0.19, green: 0.19, blue: 0.2), SVG.Color(red: 0.08, green: 0.08, blue: 0.08)], line)
            default: throw SVG.Unsupported(what: "the colour \(name)")
            }
        }
        guard let fill = fill as? Object else { return nil }
        if let text = fill["solid"] as? String { return ([try color(text)], line) }
        if let text = fill["automatic-gradient"] as? String {
            let base = try color(text)
            func light(_ part: Double) -> Double { part + (1 - part) * 0.25 }
            return ([SVG.Color(red: light(base.red), green: light(base.green), blue: light(base.blue), alpha: base.alpha), base], line)
        }
        guard let texts = fill["linear-gradient"] as? [String], !texts.isEmpty else { return nil }
        let ends = fill["orientation"] as? Object, start = ends?["start"] as? Object, stop = ends?["stop"] as? Object
        return (try texts.map(color), [number(start?["x"]) ?? 0.5, number(start?["y"]) ?? 0, number(stop?["x"]) ?? 0.5, number(stop?["y"]) ?? 1])
    }

    private func fill(_ value: Any?, on canvas: PDFCanvas) throws {
        let side = PDFCanvas.text(Self.side)
        guard let (colors, line) = try Self.colors(value) else {
            // An icon needs a background.
            return canvas.add("1 1 1 rg 0 0 \(side) \(side) re f")
        }
        canvas.add("q")
        canvas.set(fill: colors[0].alpha)
        if colors.count == 1 { canvas.add("\(colors[0].pdf) rg 0 0 \(side) \(side) re f") } else {
            let last = Double(colors.count - 1), stops = colors.enumerated().map { SVG.Gradient.Stop(place: Double($0.offset) / last, color: $0.element) }
            canvas.add("\(side) 0 0 -\(side) 0 \(side) cm")
            canvas.add("0 0 1 1 re W n")
            canvas.add(canvas.name("Shading", SVG.Gradient(coordinates: line, stops: stops, isBox: false, matrix: Matrix()).shading()) + " sh")
        }
        canvas.add("Q")
    }

    /// Reads `display-p3:0.1,0.2,0.3,1`.
    static func color(_ text: String) throws -> SVG.Color {
        let parts = text.split(separator: ":"), numbers = parts.last?.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? []
        guard parts.count == 2 else { throw SVG.Unsupported(what: "the colour \(text)") }
        if parts[0].hasSuffix("gray"), let white = numbers.first { return SVG.Color(red: white, green: white, blue: white, alpha: numbers.count > 1 ? numbers[1] : 1) }
        guard numbers.count >= 3 else { throw SVG.Unsupported(what: "the colour \(text)") }
        var rgb = Array(numbers.prefix(3))
        if parts[0].hasSuffix("p3") {
            // Display P3 to sRGB, which must be done on the light itself.
            let light = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            let mixed = [1.2249401 * light[0] - 0.2249404 * light[1], -0.0420569 * light[0] + 1.0420571 * light[1],
                         -0.0196376 * light[0] - 0.0786361 * light[1] + 1.0982735 * light[2]]
            rgb = mixed.map { $0 <= 0.0031308 ? $0 * 12.92 : 1.055 * pow($0, 1 / 2.4) - 0.055 }
        }
        rgb = rgb.map { min(1, max(0, $0)) }
        return SVG.Color(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: numbers.count > 3 ? numbers[3] : 1)
    }
}
