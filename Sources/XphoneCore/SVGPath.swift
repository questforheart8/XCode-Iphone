import Foundation

struct Point: Equatable {
    var x: Double, y: Double
    static func + (a: Point, b: Point) -> Point { .init(x: a.x + b.x, y: a.y + b.y) }
}

/// Moves, turns and stretches points, in the order `a b c d e f` that SVG and PDF share.
struct Matrix: Equatable {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0

    /// This one inside `outer`: applied first.
    func then(_ outer: Matrix) -> Matrix {
        Matrix(a: a * outer.a + b * outer.c, b: a * outer.b + b * outer.d, c: c * outer.a + d * outer.c, d: c * outer.b + d * outer.d,
               e: e * outer.a + f * outer.c + outer.e, f: e * outer.b + f * outer.d + outer.f)
    }
    func callAsFunction(_ p: Point) -> Point { .init(x: a * p.x + c * p.y + e, y: b * p.x + d * p.y + f) }
    var text: String { PDFCanvas.text([a, b, c, d, e, f]) }

    /// Reads `translate(…) rotate(…)`. The last one is applied first.
    init(svg text: String) {
        let expression = try! NSRegularExpression(pattern: "([a-zA-Z]+)\\s*\\(([^)]*)\\)"), content = text as NSString
        for match in expression.matches(in: text, range: NSRange(location: 0, length: content.length)) {
            var reader = NumberReader(content.substring(with: match.range(at: 2)))
            var n: [Double] = []
            while let next = reader.number() { n.append(next) }
            guard let first = n.first else { continue }
            let angle = first * .pi / 180, next: Matrix
            switch content.substring(with: match.range(at: 1)) {
            case "translate": next = Matrix(e: first, f: n.count > 1 ? n[1] : 0)
            case "scale": next = Matrix(a: first, d: n.count > 1 ? n[1] : first)
            case "rotate":
                let turn = Matrix(a: cos(angle), b: sin(angle), c: -sin(angle), d: cos(angle))
                next = n.count > 2 ? Matrix(e: -n[1], f: -n[2]).then(turn).then(Matrix(e: n[1], f: n[2])) : turn
            case "skewX": next = Matrix(c: tan(angle))
            case "skewY": next = Matrix(b: tan(angle))
            case "matrix" where n.count == 6: next = Matrix(a: n[0], b: n[1], c: n[2], d: n[3], e: n[4], f: n[5])
            default: continue
            }
            self = next.then(self)
        }
    }
    init(a: Double = 1, b: Double = 0, c: Double = 0, d: Double = 1, e: Double = 0, f: Double = 0) {
        (self.a, self.b, self.c, self.d, self.e, self.f) = (a, b, c, d, e, f)
    }
}

/// Reads the tightly written numbers of SVG, such as `1.5.5-2`.
struct NumberReader {
    private let bytes: [UInt8]
    private var index = 0
    init(_ text: String) { bytes = Array(text.utf8) }

    mutating func skip() { while index < bytes.count, [32, 9, 10, 13, 44].contains(bytes[index]) { index += 1 } }

    mutating func letter() -> Character? {
        skip()
        guard index < bytes.count, (65...90).contains(bytes[index]) || (97...122).contains(bytes[index]) else { return nil }
        index += 1
        return Character(UnicodeScalar(bytes[index - 1]))
    }
    /// 0 or 1, which may stand directly before the next number.
    mutating func flag() -> Bool? {
        skip()
        guard index < bytes.count, bytes[index] == 48 || bytes[index] == 49 else { return nil }
        index += 1
        return bytes[index - 1] == 49
    }
    mutating func number() -> Double? {
        skip()
        let start = index
        func isDigit() -> Bool { index < bytes.count && (48...57).contains(bytes[index]) }
        if index < bytes.count, bytes[index] == 43 || bytes[index] == 45 { index += 1 }
        while isDigit() { index += 1 }
        if index < bytes.count, bytes[index] == 46 { index += 1; while isDigit() { index += 1 } }
        if index + 1 < bytes.count, bytes[index] | 32 == 101, (48...57).contains(bytes[index + 1]) || [43, 45].contains(bytes[index + 1]) {
            index += 2
            while isDigit() { index += 1 }
        }
        guard let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)) else { index = start; return nil }
        return value
    }
}

struct VectorPath {
    enum Part { case move(Point), line(Point), curve(Point, Point, Point), close }
    private(set) var parts: [Part] = []
    private var current = Point(x: 0, y: 0), start = Point(x: 0, y: 0)

    mutating func move(_ p: Point) { parts.append(.move(p)); (current, start) = (p, p) }
    mutating func line(_ p: Point) { parts.append(.line(p)); current = p }
    mutating func curve(_ a: Point, _ b: Point, _ p: Point) { parts.append(.curve(a, b, p)); current = p }
    mutating func close() { parts.append(.close); current = start }
    mutating func append(_ other: VectorPath, _ matrix: Matrix) {
        parts += other.parts.map { part in
            switch part {
            case .move(let p): return .move(matrix(p))
            case .line(let p): return .line(matrix(p))
            case .curve(let a, let b, let p): return .curve(matrix(a), matrix(b), matrix(p))
            case .close: return .close
            }
        }
    }

    init() {}

    static func ellipse(_ center: Point, _ rx: Double, _ ry: Double) -> VectorPath {
        var path = VectorPath()
        guard rx > 0, ry > 0 else { return path }
        path.move(.init(x: center.x + rx, y: center.y))
        path.arc(rx, ry, 0, false, true, .init(x: center.x - rx, y: center.y))
        path.arc(rx, ry, 0, false, true, .init(x: center.x + rx, y: center.y))
        path.close()
        return path
    }

    static func rectangle(x: Double, y: Double, width: Double, height: Double, rx: Double = 0, ry: Double = 0) -> VectorPath {
        var path = VectorPath()
        guard width > 0, height > 0 else { return path }
        let rx = min(rx, width / 2), ry = min(ry, height / 2), right = x + width, bottom = y + height
        path.move(.init(x: x + rx, y: y))
        path.line(.init(x: right - rx, y: y))
        if rx > 0 { path.arc(rx, ry, 0, false, true, .init(x: right, y: y + ry)) }
        path.line(.init(x: right, y: bottom - ry))
        if rx > 0 { path.arc(rx, ry, 0, false, true, .init(x: right - rx, y: bottom)) }
        path.line(.init(x: x + rx, y: bottom))
        if rx > 0 { path.arc(rx, ry, 0, false, true, .init(x: x, y: bottom - ry)) }
        path.line(.init(x: x, y: y + ry))
        if rx > 0 { path.arc(rx, ry, 0, false, true, .init(x: x + rx, y: y)) }
        path.close()
        return path
    }

    /// Reads the `d` of a path. As SVG asks, a mistake ends the path but keeps what came before.
    init(svg text: String) {
        var reader = NumberReader(text), command: Character = "M", control: Point?, isCubic = false
        guard let first = reader.letter() else { return }
        command = first
        while true {
            let isRelative = command.isLowercase, base = isRelative ? current : Point(x: 0, y: 0)
            func point() -> Point? {
                guard let x = reader.number(), let y = reader.number() else { return nil }
                return base + Point(x: x, y: y)
            }
            /// The control point of the last curve, on the other side.
            func mirrored(_ cubic: Bool) -> Point {
                guard let control, isCubic == cubic else { return current }
                return Point(x: 2 * current.x - control.x, y: 2 * current.y - control.y)
            }
            func quadratic(_ c: Point, _ p: Point) {
                func between(_ q: Point) -> Point { Point(x: q.x + (c.x - q.x) * 2 / 3, y: q.y + (c.y - q.y) * 2 / 3) }
                curve(between(current), between(p), p)
                (control, isCubic) = (c, false)
            }
            var next: Point?
            switch Character(command.uppercased()) {
            case "M":
                guard let p = point() else { return }
                move(p)
                // More points after a move are lines.
                command = isRelative ? "l" : "L"
            case "L": guard let p = point() else { return }; line(p)
            case "H": guard let x = reader.number() else { return }; line(Point(x: base.x + x, y: current.y))
            case "V": guard let y = reader.number() else { return }; line(Point(x: current.x, y: base.y + y))
            case "C":
                guard let a = point(), let b = point(), let p = point() else { return }
                curve(a, b, p)
                (next, isCubic) = (b, true)
            case "S":
                guard let b = point(), let p = point() else { return }
                curve(mirrored(true), b, p)
                (next, isCubic) = (b, true)
            case "Q":
                guard let c = point(), let p = point() else { return }
                quadratic(c, p)
                next = c
            case "T":
                guard let p = point() else { return }
                let c = mirrored(false)
                quadratic(c, p)
                next = c
            case "A":
                guard let rx = reader.number(), let ry = reader.number(), let turn = reader.number(),
                      let large = reader.flag(), let sweep = reader.flag(), let p = point() else { return }
                arc(abs(rx), abs(ry), turn, large, sweep, p)
            case "Z": close()
            default: return
            }
            control = next
            if let letter = reader.letter() { command = letter } else if command.uppercased() == "Z" { return } else {
                var ahead = reader
                if ahead.number() == nil { return }
            }
        }
    }

    /// An SVG arc as curves, each at most a quarter turn. From the notes on arcs in the SVG standard.
    mutating func arc(_ rx: Double, _ ry: Double, _ turn: Double, _ large: Bool, _ sweep: Bool, _ end: Point) {
        guard rx > 0, ry > 0, current != end else { if current != end { line(end) }; return }
        let phi = turn * .pi / 180, cosine = cos(phi), sine = sin(phi), from = current
        let dx = (from.x - end.x) / 2, dy = (from.y - end.y) / 2
        let x1 = cosine * dx + sine * dy, y1 = -sine * dx + cosine * dy
        let reach = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry), grow = reach > 1 ? reach.squareRoot() : 1
        let rx = rx * grow, ry = ry * grow
        let below = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var factor = below == 0 ? 0 : max(0, (rx * rx * ry * ry - below) / below).squareRoot()
        if large == sweep { factor = -factor }
        let cx1 = factor * rx * y1 / ry, cy1 = -factor * ry * x1 / rx
        let cx = cosine * cx1 - sine * cy1 + (from.x + end.x) / 2, cy = sine * cx1 + cosine * cy1 + (from.y + end.y) / 2
        let first = atan2((y1 - cy1) / ry, (x1 - cx1) / rx)
        var sweepAngle = atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - first
        if sweep, sweepAngle < 0 { sweepAngle += 2 * .pi }
        if !sweep, sweepAngle > 0 { sweepAngle -= 2 * .pi }
        let count = max(1, Int((abs(sweepAngle) / (.pi / 2) - 1e-9).rounded(.up))), step = sweepAngle / Double(count), k = 4 / 3 * tan(step / 4)
        func place(_ x: Double, _ y: Double) -> Point { Point(x: cx + cosine * rx * x - sine * ry * y, y: cy + sine * rx * x + cosine * ry * y) }
        for index in 0..<count {
            let a = first + Double(index) * step, b = a + step
            curve(place(cos(a) - k * sin(a), sin(a) + k * cos(a)), place(cos(b) + k * sin(b), sin(b) - k * cos(b)),
                  index == count - 1 ? end : place(cos(b), sin(b)))
        }
    }

    /// The box around the path.
    var box: (x: Double, y: Double, width: Double, height: Double)? {
        var points: [Point] = [], last = Point(x: 0, y: 0)
        for part in parts {
            switch part {
            case .move(let p), .line(let p): points.append(p); last = p
            case .curve(let a, let b, let p):
                for index in 1...32 {
                    let t = Double(index) / 32, u = 1 - t
                    func mix(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double) -> Double {
                        let near = u * u * (u * p0 + 3 * t * p1), far = t * t * (3 * u * p2 + t * p3)
                        return near + far
                    }
                    points.append(Point(x: mix(last.x, a.x, b.x, p.x), y: mix(last.y, a.y, b.y, p.y)))
                }
                last = p
            case .close: break
            }
        }
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(), let top = points.map(\.y).min(), let bottom = points.map(\.y).max() else { return nil }
        return (left, top, right - left, bottom - top)
    }

    var pdf: String {
        parts.map { part in
            switch part {
            case .move(let p): return PDFCanvas.text([p.x, p.y]) + " m"
            case .line(let p): return PDFCanvas.text([p.x, p.y]) + " l"
            case .curve(let a, let b, let p): return PDFCanvas.text([a.x, a.y, b.x, b.y, p.x, p.y]) + " c"
            case .close: return "h"
            }
        }.joined(separator: "\n")
    }
}
