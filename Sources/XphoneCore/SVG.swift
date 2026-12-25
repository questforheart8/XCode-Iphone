import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Turns SVG pictures into PDFs, which iOS can draw. Covers what drawing programs export for icons and illustrations:
/// shapes, paths, groups, gradients, clipping, masks and simple styles. Anything else is refused by name, so that a
/// picture is never drawn wrongly without a warning.
struct SVG {
    struct Unsupported: Error, LocalizedError, Equatable {
        let what: String
        var errorDescription: String? { "it uses \(what), which Xphone can't draw" }
    }

    struct Color: Equatable {
        var red, green, blue: Double
        var alpha = 1.0
        var pdf: String { PDFCanvas.text([red, green, blue]) }
    }

    let width: Double, height: Double
    private let root: Node, ids: [String: Node], rules: [(selector: String, values: [String: String])]
    private let view: Matrix
    /// Counts what was drawn. A few lines of SVG can repeat themselves into millions of shapes.
    private final class Counter { var parts = 0 }
    private let counter = Counter()
    static let mostParts = 50_000
    private func count(_ parts: Int = 1) throws {
        counter.parts += parts
        guard counter.parts <= Self.mostParts else { throw Unsupported(what: "too many shapes") }
    }
    /// Draws everything in one colour, as an icon's layer may ask for.
    var tint: Color?

    init(_ data: Data) throws {
        let reader = Reader(), parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = reader.root, root.name == "svg" else { throw Unsupported(what: "a form that isn't SVG") }
        (self.root, ids) = (root, reader.ids)
        rules = try Self.rules(reader.css)
        var box: [Double] = [], numbers = NumberReader(root.values["viewBox"] ?? "")
        while let next = numbers.number() { box.append(next) }
        func length(_ name: String) -> Double? { root.values[name].flatMap { $0.hasSuffix("%") ? nil : Self.length($0) } }
        let hasBox = box.count == 4 && box[2] > 0 && box[3] > 0
        let width = length("width") ?? length("height").flatMap { hasBox ? $0 * box[2] / box[3] : nil } ?? (hasBox ? box[2] : 100)
        let height = length("height") ?? (hasBox ? width * box[3] / box[2] : 100)
        guard width > 0, height > 0, width <= 4096, height <= 4096 else { throw Unsupported(what: "an unusual size") }
        (self.width, self.height) = (width, height)
        view = hasBox ? Self.fit(box, width, height, root.values["preserveAspectRatio"]) : Matrix()
    }

    /// The picture as a one-page PDF.
    func pdf() throws -> Data {
        let file = PDFFile(), page = PDFCanvas(file)
        try draw(on: page, Matrix(d: -1, f: height))
        return file.finish(page, width: width, height: height)
    }

    /// Draws the picture with its top left corner at the start of `matrix`, which turns SVG's downward y axis as needed.
    func draw(on canvas: PDFCanvas, _ matrix: Matrix) throws {
        let full = view.then(matrix)
        counter.parts = 0
        canvas.add("q")
        canvas.add(matrix.text + " cm")
        canvas.add("0 0 \(PDFCanvas.text(width)) \(PDFCanvas.text(height)) re W n")
        canvas.add(view.text + " cm")
        let style = try self.style(of: root, Style())
        try draw(children: root, style, canvas, full, depth: 0)
        canvas.add("Q")
    }

    /// Fits a view box into a size, in the middle unless it says otherwise.
    private static func fit(_ box: [Double], _ width: Double, _ height: Double, _ rule: String?) -> Matrix {
        let rule = rule ?? "xMidYMid", sx = width / box[2], sy = height / box[3]
        if rule.hasPrefix("none") { return Matrix(a: sx, d: sy, e: -box[0] * sx, f: -box[1] * sy) }
        let scale = rule.contains("slice") ? max(sx, sy) : min(sx, sy)
        func part(_ letter: String) -> Double { rule.contains(letter + "Min") ? 0 : rule.contains(letter + "Max") ? 1 : 0.5 }
        return Matrix(a: scale, d: scale, e: (width - box[2] * scale) * part("x") - box[0] * scale, f: (height - box[3] * scale) * part("Y") - box[1] * scale)
    }

    // MARK: Reading

    private final class Node {
        let name: String, values: [String: String]
        var children: [Node] = []
        init(_ name: String, _ values: [String: String]) { (self.name, self.values) = (name, values) }
        var link: String? { (values["href"] ?? values["xlink:href"]).flatMap { $0.hasPrefix("#") ? String($0.dropFirst()) : nil } }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var root: Node?, ids: [String: Node] = [:], css = ""
        private var open: [Node] = []

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let name = element.hasPrefix("svg:") ? String(element.dropFirst(4)) : element, node = Node(name, attributes)
            if let last = open.last { last.children.append(node) } else { root = node }
            if let id = attributes["id"], ids[id] == nil { ids[id] = node }
            open.append(node)
        }
        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) { open.removeLast() }
        func parser(_ parser: XMLParser, foundCharacters text: String) { if open.last?.name == "style" { css += text } }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { if open.last?.name == "style" { css += String(decoding: data, as: UTF8.self) } }
    }

    private static func rules(_ css: String) throws -> [(selector: String, values: [String: String])] {
        let clean = css.replacingOccurrences(of: "/\\*[\\s\\S]*?\\*/", with: "", options: .regularExpression)
        var result: [(selector: String, values: [String: String])] = []
        for block in clean.components(separatedBy: "}") {
            let parts = block.components(separatedBy: "{")
            guard parts.count == 2 else { if block.allSatisfy(\.isWhitespace) { continue } else { throw Unsupported(what: "a complicated style sheet") } }
            for selector in parts[0].split(separator: ",") {
                let name = selector.trimmingCharacters(in: .whitespacesAndNewlines)
                guard name.range(of: "^[.#]?[A-Za-z_][A-Za-z0-9_-]*$", options: .regularExpression) != nil else { throw Unsupported(what: "a complicated style sheet") }
                result.append((name, values(parts[1])))
            }
        }
        // Rules for a kind of shape count less than classes, and those less than names.
        func rank(_ name: String) -> Int { name.hasPrefix("#") ? 2 : name.hasPrefix(".") ? 1 : 0 }
        return result.enumerated().sorted { (rank($0.element.selector), $0.offset) < (rank($1.element.selector), $1.offset) }.map(\.element)
    }

    private static func values(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in text.split(separator: ";") {
            let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if pair.count == 2 { result[pair[0]] = pair[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces) }
        }
        return result
    }

    private func attributes(of node: Node) -> [String: String] {
        var result = node.values
        let classes = Set((node.values["class"] ?? "").split(separator: " ").map { "." + $0 })
        for rule in rules where rule.selector == node.name || classes.contains(rule.selector) || rule.selector == "#" + (node.values["id"] ?? "") {
            result.merge(rule.values) { $1 }
        }
        if let own = node.values["style"] { result.merge(Self.values(own)) { $1 } }
        return result
    }

    static func length(_ text: String) -> Double? {
        var reader = NumberReader(text)
        guard let number = reader.number() else { return nil }
        let unit = text.trimmingCharacters(in: .whitespaces).drop { !$0.isLetter || $0 == "e" }
        return number * (["pt": 4.0 / 3, "pc": 16, "in": 96, "cm": 96 / 2.54, "mm": 96 / 25.4, "em": 16, "rem": 16][String(unit)] ?? 1)
    }

    // MARK: Styles

    private enum Paint { case none, color(Color), link(String, Color?) }

    private struct Style {
        var fill = Paint.color(Color(red: 0, green: 0, blue: 0)), stroke = Paint.none
        var fillOpacity = 1.0, strokeOpacity = 1.0, strokeWidth = 1.0, cap = 0, join = 0, miter = 4.0, dash: [Double] = [], dashStart = 0.0
        var isEvenOdd = false, clipsEvenOdd = false, isHidden = false, color = Color(red: 0, green: 0, blue: 0)
    }

    private func style(of node: Node, _ parent: Style) throws -> Style {
        var style = parent
        let all = attributes(of: node).filter { $0.value != "inherit" }
        func number(_ name: String) -> Double? { all[name].flatMap { $0.hasSuffix("%") ? Self.length($0).map { $0 / 100 } : Self.length($0) } }
        if let text = all["color"], let color = try Self.color(text) { style.color = color }
        func paint(_ name: String, _ old: Paint) throws -> Paint {
            guard let text = all[name] else { return old }
            if text == "none" || text == "transparent" { return .none }
            if text.lowercased() == "currentcolor" { return .color(style.color) }
            if let id = Self.link(text) {
                let rest = text.drop { $0 != ")" }.dropFirst().trimmingCharacters(in: .whitespaces)
                return .link(id, rest.isEmpty || rest == "none" ? nil : try Self.color(rest))
            }
            return try Self.color(text).map(Paint.color) ?? old
        }
        style.fill = try paint("fill", style.fill)
        style.stroke = try paint("stroke", style.stroke)
        style.fillOpacity = number("fill-opacity").map { min(1, max(0, $0)) } ?? style.fillOpacity
        style.strokeOpacity = number("stroke-opacity").map { min(1, max(0, $0)) } ?? style.strokeOpacity
        style.strokeWidth = number("stroke-width") ?? style.strokeWidth
        style.miter = number("stroke-miterlimit") ?? style.miter
        style.cap = all["stroke-linecap"].map { ["round": 1, "square": 2][$0] ?? 0 } ?? style.cap
        style.join = all["stroke-linejoin"].map { ["round": 1, "bevel": 2][$0] ?? 0 } ?? style.join
        if let dash = all["stroke-dasharray"] {
            var reader = NumberReader(dash.replacingOccurrences(of: "px", with: "")), list: [Double] = []
            while let next = reader.number() { list.append(next) }
            style.dash = list.contains { $0 > 0 } ? list.count % 2 == 0 ? list : list + list : []
        }
        style.dashStart = number("stroke-dashoffset") ?? style.dashStart
        style.isEvenOdd = all["fill-rule"].map { $0 == "evenodd" } ?? style.isEvenOdd
        style.clipsEvenOdd = all["clip-rule"].map { $0 == "evenodd" } ?? style.clipsEvenOdd
        style.isHidden = all["visibility"].map { $0 != "visible" } ?? style.isHidden
        return style
    }

    private static func link(_ text: String) -> String? {
        guard let range = text.range(of: "url\\(\\s*[\"']?#[^)\"']+", options: .regularExpression) else { return nil }
        return String(text[range].drop { $0 != "#" }.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    static func color(_ text: String) throws -> Color? {
        let text = text.lowercased().trimmingCharacters(in: .whitespaces)
        func hex(_ digits: String) -> Color? {
            let full = digits.count < 5 ? digits.map { "\($0)\($0)" }.joined() : digits
            guard [6, 8].contains(full.count), let value = UInt64(full, radix: 16) else { return nil }
            let shift = full.count == 8 ? 8 : 0
            func part(_ place: Int) -> Double { Double(value >> UInt64(place + shift) & 255) / 255 }
            return Color(red: part(16), green: part(8), blue: part(0), alpha: shift == 8 ? Double(value & 255) / 255 : 1)
        }
        if text.hasPrefix("#") { return hex(String(text.dropFirst())) }
        if text == "transparent" { return Color(red: 0, green: 0, blue: 0, alpha: 0) }
        if let known = names[text] { return hex(known) }
        guard let open = text.firstIndex(of: "("), text.hasSuffix(")") else {
            if text.isEmpty || text == "currentcolor" { return nil }
            throw Unsupported(what: "the colour \(text)")
        }
        let parts = text[text.index(after: open)...].dropLast().split { " ,/".contains($0) }.map(String.init)
        func value(_ index: Int, _ whole: Double) -> Double {
            guard index < parts.count else { return 1 }
            return min(1, max(0, (length(parts[index]) ?? 0) / (parts[index].hasSuffix("%") ? 100 : whole)))
        }
        switch text[..<open] {
        case "rgb", "rgba": return Color(red: value(0, 255), green: value(1, 255), blue: value(2, 255), alpha: value(3, 1))
        case "hsl", "hsla":
            let hue = (length(parts.first ?? "") ?? 0).truncatingRemainder(dividingBy: 360) / 30, s = value(1, 100), l = value(2, 100), reach = s * min(l, 1 - l)
            func part(_ n: Double) -> Double {
                let k = (n + hue + 12).truncatingRemainder(dividingBy: 12)
                return l - reach * max(-1, min(k - 3, 9 - k, 1))
            }
            return Color(red: part(0), green: part(8), blue: part(4), alpha: value(3, 1))
        default: throw Unsupported(what: "the colour \(text)")
        }
    }

    // MARK: Drawing

    private static let ignored: Set<String> = ["defs", "title", "desc", "metadata", "style", "linearGradient", "radialGradient", "clipPath", "mask", "symbol", "marker", "script", "filter", "pattern"]
    private static let groups: Set<String> = ["g", "a", "svg", "switch", "use"]

    private func draw(children node: Node, _ style: Style, _ canvas: PDFCanvas, _ place: Matrix, depth: Int) throws {
        for child in node.children { try draw(child, style, canvas, place, depth: depth + 1) }
    }

    /// `place` leads from the current coordinates to those that the canvas started with.
    private func draw(_ node: Node, _ parent: Style, _ canvas: PDFCanvas, _ place: Matrix, depth: Int) throws {
        // Things that contain themselves would go on for ever.
        guard depth < 60 else { throw Unsupported(what: "parts that contain themselves") }
        try count()
        guard !Self.ignored.contains(node.name), !node.name.contains(":") else { return }
        let all = attributes(of: node)
        guard all["display"] != "none" else { return }
        let path = try path(of: node)
        guard path != nil || Self.groups.contains(node.name) else {
            throw Unsupported(what: ["text": "text", "image": "a picture inside it", "foreignObject": "a web page inside it"][node.name] ?? "<\(node.name)>")
        }
        if let filter = all["filter"], filter != "none" { throw Unsupported(what: "a filter, such as a shadow or blur") }
        if let mode = all["mix-blend-mode"], mode != "normal" { throw Unsupported(what: "a blend mode") }
        for name in ["marker-start", "marker-mid", "marker-end"] where all[name].map({ $0 != "none" }) == true { throw Unsupported(what: "arrow heads") }

        let style = try self.style(of: node, parent)
        canvas.add("q")
        defer { canvas.add("Q") }
        var place = place
        func apply(_ matrix: Matrix) {
            guard matrix != Matrix() else { return }
            canvas.add(matrix.text + " cm")
            place = matrix.then(place)
        }
        apply(Matrix(svg: node.values["transform"] ?? all["transform"]?.replacingOccurrences(of: "px|deg", with: "", options: .regularExpression) ?? ""))
        if let id = all["clip-path"].flatMap(Self.link) { try clip(id, path, canvas) }

        func body(_ canvas: PDFCanvas, _ place: Matrix) throws {
            guard !style.isHidden || path == nil else { return }
            if let path { return try paint(path, style, canvas, place) }
            guard node.name == "use" || node.name == "svg" else { return try draw(children: node, style, canvas, place, depth: depth) }
            func number(_ name: String) -> Double? { node.values[name].flatMap { $0.hasSuffix("%") ? nil : Self.length($0) } }
            var inner = Matrix(e: number("x") ?? 0, f: number("y") ?? 0), target = node
            if node.name == "use" {
                guard let id = node.link, let found = ids[id] else { return }
                target = found
            }
            if target.name == "symbol" || target.name == "svg" {
                var box: [Double] = [], reader = NumberReader(target.values["viewBox"] ?? "")
                while let next = reader.number() { box.append(next) }
                if box.count == 4, box[2] > 0, box[3] > 0 {
                    let width = number("width") ?? target.values["width"].flatMap(Self.length) ?? box[2], height = number("height") ?? target.values["height"].flatMap(Self.length) ?? box[3]
                    inner = Self.fit(box, width, height, target.values["preserveAspectRatio"]).then(inner)
                }
            }
            canvas.add("q")
            canvas.add(inner.text + " cm")
            if target.name == "symbol" || target.name == "svg" {
                try draw(children: target, try self.style(of: target, style), canvas, inner.then(place), depth: depth)
            } else {
                try draw(target, style, canvas, inner.then(place), depth: depth + 1)
            }
            canvas.add("Q")
        }

        let opacity = min(1, max(0, all["opacity"].flatMap { $0.hasSuffix("%") ? Self.length($0).map { $0 / 100 } : Self.length($0) } ?? 1))
        let mask = try all["mask"].flatMap(Self.link).flatMap { ids[$0] }.map { try self.mask($0, path, canvas.file, depth: depth) }
        if opacity < 1 || mask != nil { try canvas.group(opacity: opacity, mask: mask) { try body($0, Matrix()) } } else { try body(canvas, place) }
    }

    private func path(of node: Node) throws -> VectorPath? {
        func number(_ name: String, _ whole: Double = 0) -> Double {
            guard let text = node.values[name], let value = Self.length(text) else { return 0 }
            return text.hasSuffix("%") ? value / 100 * whole : value
        }
        var viewWidth = width, viewHeight = height
        if let box = root.values["viewBox"] {
            var reader = NumberReader(box)
            _ = (reader.number(), reader.number())
            if let w = reader.number(), let h = reader.number() { (viewWidth, viewHeight) = (w, h) }
        }
        switch node.name {
        case "path": return VectorPath(svg: node.values["d"] ?? "")
        case "rect":
            let rx = node.values["rx"].map { _ in number("rx", viewWidth) }, ry = node.values["ry"].map { _ in number("ry", viewHeight) }
            return .rectangle(x: number("x", viewWidth), y: number("y", viewHeight), width: number("width", viewWidth), height: number("height", viewHeight), rx: rx ?? ry ?? 0, ry: ry ?? rx ?? 0)
        case "circle":
            let r = number("r", ((viewWidth * viewWidth + viewHeight * viewHeight) / 2).squareRoot())
            return .ellipse(.init(x: number("cx", viewWidth), y: number("cy", viewHeight)), r, r)
        case "ellipse": return .ellipse(.init(x: number("cx", viewWidth), y: number("cy", viewHeight)), number("rx", viewWidth), number("ry", viewHeight))
        case "line":
            var path = VectorPath()
            path.move(.init(x: number("x1", viewWidth), y: number("y1", viewHeight)))
            path.line(.init(x: number("x2", viewWidth), y: number("y2", viewHeight)))
            return path
        case "polyline", "polygon":
            var path = VectorPath(), reader = NumberReader(node.values["points"] ?? "")
            while let x = reader.number(), let y = reader.number() { path.parts.isEmpty ? path.move(.init(x: x, y: y)) : path.line(.init(x: x, y: y)) }
            if node.name == "polygon", !path.parts.isEmpty { path.close() }
            return path
        default: return nil
        }
    }

    /// How a gradient, clip or mask that is measured by the shape's box gets to the shape's place.
    private static func box(_ path: VectorPath?) throws -> Matrix {
        guard let path else { throw Unsupported(what: "a mask that fits itself to a group") }
        guard let box = path.box else { return Matrix() }
        return Matrix(a: box.width, d: box.height, e: box.x, f: box.y)
    }

    private func clip(_ id: String, _ shape: VectorPath?, _ canvas: PDFCanvas) throws {
        guard let node = ids[id], node.name == "clipPath" else { return }
        let outer = node.values["clipPathUnits"] == "objectBoundingBox" ? try Self.box(shape) : Matrix()
        if let other = attributes(of: node)["clip-path"].flatMap(Self.link), other != id { try clip(other, shape, canvas) }
        var all = VectorPath(), isEvenOdd = false
        func collect(_ node: Node, _ matrix: Matrix, _ parent: Style, depth: Int) throws {
            guard depth < 20, attributes(of: node)["display"] != "none" else { return }
            let style = try self.style(of: node, parent), matrix = Matrix(svg: node.values["transform"] ?? "").then(matrix)
            try count()
            if let path = try path(of: node) {
                try count(path.parts.count / 100)
                all.append(path, matrix)
                isEvenOdd = isEvenOdd || style.clipsEvenOdd
            } else if node.name == "use", let target = node.link.flatMap({ ids[$0] }) {
                let move = Matrix(e: node.values["x"].flatMap(Self.length) ?? 0, f: node.values["y"].flatMap(Self.length) ?? 0)
                try collect(target, move.then(matrix), style, depth: depth + 1)
            } else if !Self.ignored.contains(node.name) { throw Unsupported(what: "a cut-out made with <\(node.name)>") }
        }
        let own = Matrix(svg: node.values["transform"] ?? "").then(outer), style = try self.style(of: node, Style())
        for child in node.children { try collect(child, own, style, depth: 0) }
        // Without shapes, nothing is left to see.
        canvas.add(all.parts.isEmpty ? "0 0 0 0 re W n" : all.pdf + "\n" + (isEvenOdd ? "W* n" : "W n"))
    }

    private func mask(_ node: Node, _ shape: VectorPath?, _ file: PDFFile, depth: Int) throws -> (form: Int, isAlpha: Bool) {
        guard node.name == "mask" else { throw Unsupported(what: "a broken mask") }
        let inner = PDFCanvas(file), isAlpha = attributes(of: node)["mask-type"] == "alpha"
        var plain = self
        plain.tint = nil
        let start = node.values["maskContentUnits"] == "objectBoundingBox" ? try Self.box(shape) : Matrix()
        inner.add(start.text + " cm")
        try plain.draw(children: node, try self.style(of: node, Style()), inner, start, depth: depth + 1)
        return (inner.form(), isAlpha)
    }

    private func paint(_ path: VectorPath, _ style: Style, _ canvas: PDFCanvas, _ place: Matrix) throws {
        guard !path.parts.isEmpty else { return }
        // Long outlines that are used again and again add up as well.
        try count(path.parts.count / 100)
        let text = path.pdf
        switch style.fill {
        case .none: break
        case .link(let id, let other):
            if tint == nil, let gradient = try gradient(id) {
                if case .color(let color)? = gradient.plain { fill(text, color, style, canvas); break }
                guard gradient.plain == nil else { break }
                let matrix = gradient.isBox ? gradient.matrix.then(try Self.box(path)) : gradient.matrix
                canvas.add("q")
                canvas.add(text)
                canvas.add(style.isEvenOdd ? "W* n" : "W n")
                canvas.add(matrix.text + " cm")
                var soft: (Int, Bool)?
                if gradient.stops.contains(where: { $0.color.alpha < 1 }) {
                    let gray = PDFCanvas(canvas.file)
                    gray.add(gray.name("Shading", gradient.shading(gray: true)) + " sh")
                    soft = (gray.form(gray: true), false)
                }
                canvas.set(fill: style.fillOpacity, mask: soft)
                canvas.add(canvas.name("Shading", gradient.shading()) + " sh")
                canvas.add("Q")
            } else if let color = tint ?? other { fill(text, color, style, canvas) }
        case .color(let color): fill(text, tint.map { Color(red: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha * color.alpha) } ?? color, style, canvas)
        }
        guard style.strokeWidth > 0 else { return }
        var pen: String?, alpha = style.strokeOpacity
        switch style.stroke {
        case .none: return
        case .color(let color):
            pen = (tint ?? color).pdf + " RG"
            alpha *= color.alpha * (tint?.alpha ?? 1)
        case .link(let id, let other):
            if tint == nil, let gradient = try gradient(id) {
                if case .color(let color)? = gradient.plain { pen = color.pdf + " RG"; alpha *= color.alpha; break }
                guard gradient.plain == nil else { return }
                guard !gradient.stops.contains(where: { $0.color.alpha < 1 }) else { throw Unsupported(what: "a line with a see-through gradient") }
                let matrix = (gradient.isBox ? gradient.matrix.then(try Self.box(path)) : gradient.matrix).then(place)
                pen = "/Pattern CS " + canvas.name("Pattern", "<< /PatternType 2 /Matrix [\(matrix.text)] /Shading \(gradient.shading()) >>") + " SCN"
            } else if let color = tint ?? other { pen = color.pdf + " RG"; alpha *= color.alpha }
        }
        guard let pen else { return }
        canvas.add("q")
        canvas.set(stroke: alpha)
        canvas.add("\(pen) \(PDFCanvas.text(style.strokeWidth)) w \(style.cap) J \(style.join) j \(PDFCanvas.text(max(1, style.miter))) M")
        if !style.dash.isEmpty { canvas.add("[\(PDFCanvas.text(style.dash))] \(PDFCanvas.text(style.dashStart)) d") }
        canvas.add(text + "\nS\nQ")
    }

    private func fill(_ path: String, _ color: Color, _ style: Style, _ canvas: PDFCanvas) {
        canvas.add("q")
        canvas.set(fill: style.fillOpacity * color.alpha)
        canvas.add("\(color.pdf) rg\n\(path)\n\(style.isEvenOdd ? "f*" : "f")\nQ")
    }

    // MARK: Gradients

    private func gradient(_ id: String) throws -> Gradient? {
        guard let first = ids[id] else { return nil }
        guard ["linearGradient", "radialGradient"].contains(first.name) else { throw Unsupported(what: "a pattern as a colour") }
        // A gradient can take what it doesn't say from another.
        var chain = [first]
        while let next = chain.last?.link.flatMap({ ids[$0] }), chain.count < 10 { chain.append(next) }
        func value(_ name: String) -> String? { chain.lazy.compactMap { $0.values[name] }.first }
        let isBox = value("gradientUnits") != "userSpaceOnUse"
        func number(_ name: String, _ standard: Double) -> Double {
            guard let text = value(name), let number = Self.length(text) else { return standard }
            return text.hasSuffix("%") ? number / 100 * (isBox ? 1 : ["x", "cx", "fx"].contains(name.filter(\.isLetter)) ? width : height) : number
        }
        if let spread = value("spreadMethod"), spread != "pad" { throw Unsupported(what: "a repeating gradient") }
        var stops: [Gradient.Stop] = [], last = 0.0
        for node in chain.first(where: { $0.children.contains { $0.name == "stop" } })?.children ?? [] where node.name == "stop" {
            let all = attributes(of: node), offset = all["offset"] ?? "0"
            last = min(1, max(last, (Self.length(offset) ?? 0) / (offset.hasSuffix("%") ? 100 : 1)))
            var color = try Self.color(all["stop-color"] ?? "black") ?? Color(red: 0, green: 0, blue: 0)
            color.alpha *= all["stop-opacity"].flatMap { $0.hasSuffix("%") ? Self.length($0).map { $0 / 100 } : Self.length($0) } ?? 1
            stops.append(.init(place: last, color: color))
        }
        let coordinates: [Double]
        if first.name == "linearGradient" {
            coordinates = [number("x1", 0), number("y1", 0), number("x2", isBox ? 1 : width), number("y2", 0)]
        } else {
            let middle = isBox ? (0.5, 0.5) : (width / 2, height / 2), cx = number("cx", middle.0), cy = number("cy", middle.1)
            coordinates = [number("fx", cx), number("fy", cy), number("fr", 0), cx, cy, number("r", isBox ? 0.5 : width / 2)]
        }
        return Gradient(coordinates: coordinates, stops: stops, isBox: isBox, matrix: Matrix(svg: value("gradientTransform") ?? ""))
    }

    struct Gradient {
        struct Stop { let place: Double, color: Color }
        enum Plain { case nothing, color(Color) }
        /// Four numbers for a line, six for two circles.
        let coordinates: [Double], stops: [Stop], isBox: Bool, matrix: Matrix

        /// Set when there is nothing to blend.
        var plain: Plain? {
            guard let last = stops.last else { return .nothing }
            let isPoint = coordinates.count == 4 ? coordinates[0] == coordinates[2] && coordinates[1] == coordinates[3] : coordinates[5] <= 0
            return stops.count == 1 || isPoint ? .color(last.color) : nil
        }

        func shading(gray: Bool = false) -> String {
            func text(_ color: Color) -> String { gray ? PDFCanvas.text(color.alpha) : color.pdf }
            var all = stops
            if all[0].place > 0 { all.insert(.init(place: 0, color: all[0].color), at: 0) }
            if all.last!.place < 1 { all.append(.init(place: 1, color: all.last!.color)) }
            // Two stops at one place make a sharp edge, which needs a tiny distance in a PDF.
            var places = all.map(\.place)
            for index in places.indices.dropFirst() where places[index] <= places[index - 1] { places[index] = places[index - 1] + 1e-5 }
            let end = places.last!
            let functions = zip(all, all.dropFirst()).map { "<< /FunctionType 2 /Domain [0 1] /C0 [\(text($0.color))] /C1 [\(text($1.color))] /N 1 >>" }
            let function = functions.count == 1 ? functions[0]
                : "<< /FunctionType 3 /Domain [0 1] /Functions [\(functions.joined(separator: " "))] /Bounds [\(PDFCanvas.text(places.dropFirst().dropLast().map { $0 / end }))] "
                    + "/Encode [\(functions.map { _ in "0 1" }.joined(separator: " "))] >>"
            return "<< /ShadingType \(coordinates.count == 4 ? 2 : 3) /ColorSpace /\(gray ? "DeviceGray" : "DeviceRGB") /Coords [\(PDFCanvas.text(coordinates))] /Extend [true true] /Function \(function) >>"
        }
    }

    /// The colour names of CSS.
    private static let names: [String: String] = Dictionary(uniqueKeysWithValues: """
    aliceblue:f0f8ff antiquewhite:faebd7 aqua:00ffff aquamarine:7fffd4 azure:f0ffff beige:f5f5dc bisque:ffe4c4 black:000000 blanchedalmond:ffebcd
    blue:0000ff blueviolet:8a2be2 brown:a52a2a burlywood:deb887 cadetblue:5f9ea0 chartreuse:7fff00 chocolate:d2691e coral:ff7f50 cornflowerblue:6495ed
    cornsilk:fff8dc crimson:dc143c cyan:00ffff darkblue:00008b darkcyan:008b8b darkgoldenrod:b8860b darkgray:a9a9a9 darkgreen:006400 darkgrey:a9a9a9
    darkkhaki:bdb76b darkmagenta:8b008b darkolivegreen:556b2f darkorange:ff8c00 darkorchid:9932cc darkred:8b0000 darksalmon:e9967a darkseagreen:8fbc8f
    darkslateblue:483d8b darkslategray:2f4f4f darkslategrey:2f4f4f darkturquoise:00ced1 darkviolet:9400d3 deeppink:ff1493 deepskyblue:00bfff
    dimgray:696969 dimgrey:696969 dodgerblue:1e90ff firebrick:b22222 floralwhite:fffaf0 forestgreen:228b22 fuchsia:ff00ff gainsboro:dcdcdc
    ghostwhite:f8f8ff gold:ffd700 goldenrod:daa520 gray:808080 green:008000 greenyellow:adff2f grey:808080 honeydew:f0fff0 hotpink:ff69b4
    indianred:cd5c5c indigo:4b0082 ivory:fffff0 khaki:f0e68c lavender:e6e6fa lavenderblush:fff0f5 lawngreen:7cfc00 lemonchiffon:fffacd lightblue:add8e6
    lightcoral:f08080 lightcyan:e0ffff lightgoldenrodyellow:fafad2 lightgray:d3d3d3 lightgreen:90ee90 lightgrey:d3d3d3 lightpink:ffb6c1
    lightsalmon:ffa07a lightseagreen:20b2aa lightskyblue:87cefa lightslategray:778899 lightslategrey:778899 lightsteelblue:b0c4de lightyellow:ffffe0
    lime:00ff00 limegreen:32cd32 linen:faf0e6 magenta:ff00ff maroon:800000 mediumaquamarine:66cdaa mediumblue:0000cd mediumorchid:ba55d3
    mediumpurple:9370db mediumseagreen:3cb371 mediumslateblue:7b68ee mediumspringgreen:00fa9a mediumturquoise:48d1cc mediumvioletred:c71585
    midnightblue:191970 mintcream:f5fffa mistyrose:ffe4e1 moccasin:ffe4b5 navajowhite:ffdead navy:000080 oldlace:fdf5e6 olive:808000 olivedrab:6b8e23
    orange:ffa500 orangered:ff4500 orchid:da70d6 palegoldenrod:eee8aa palegreen:98fb98 paleturquoise:afeeee palevioletred:db7093 papayawhip:ffefd5
    peachpuff:ffdab9 peru:cd853f pink:ffc0cb plum:dda0dd powderblue:b0e0e6 purple:800080 rebeccapurple:663399 red:ff0000 rosybrown:bc8f8f
    royalblue:4169e1 saddlebrown:8b4513 salmon:fa8072 sandybrown:f4a460 seagreen:2e8b57 seashell:fff5ee sienna:a0522d silver:c0c0c0 skyblue:87ceeb
    slateblue:6a5acd slategray:708090 slategrey:708090 snow:fffafa springgreen:00ff7f steelblue:4682b4 tan:d2b48c teal:008080 thistle:d8bfd8
    tomato:ff6347 turquoise:40e0d0 violet:ee82ee wheat:f5deb3 white:ffffff whitesmoke:f5f5f5 yellow:ffff00 yellowgreen:9acd32
    """.split(whereSeparator: \.isWhitespace).map { pair in
        let parts = pair.split(separator: ":")
        return (String(parts[0]), String(parts[1]))
    })
}
