import Foundation

/// Writes a small PDF: just what vector pictures and icons need. iOS can draw PDFs, but not SVGs.
final class PDFFile {
    private var objects: [Data] = []

    func add(_ dictionary: String, stream: Data? = nil) -> Int {
        var data = Data(dictionary.utf8)
        if let stream {
            data = Data("<< \(dictionary) /Length \(stream.count) >>\nstream\n".utf8) + stream + Data("\nendstream".utf8)
        }
        objects.append(data)
        return objects.count
    }

    /// The finished file, with one page.
    func finish(_ page: PDFCanvas, width: Double, height: Double) -> Data {
        let content = add("", stream: Data(page.content.utf8)), count = objects.count
        _ = add("<< /Type /Page /Parent \(count + 2) 0 R /MediaBox [0 0 \(PDFCanvas.text(width)) \(PDFCanvas.text(height))] /Contents \(content) 0 R /Resources \(page.resources) "
            + "/Group << /S /Transparency /CS /DeviceRGB >> >>")
        _ = add("<< /Type /Pages /Kids [\(count + 1) 0 R] /Count 1 >>")
        _ = add("<< /Type /Catalog /Pages \(count + 2) 0 R >>")
        var result = Data("%PDF-1.7\n".utf8), places: [Int] = []
        for (index, object) in objects.enumerated() {
            places.append(result.count)
            result += Data("\(index + 1) 0 obj\n".utf8) + object + Data("\nendobj\n".utf8)
        }
        let table = result.count
        result += Data("xref\n0 \(places.count + 1)\n0000000000 65535 f \n".utf8)
        for place in places { result += Data((String(repeating: "0", count: 10 - "\(place)".count) + "\(place) 00000 n \n").utf8) }
        return result + Data("trailer\n<< /Size \(places.count + 1) /Root \(count + 3) 0 R >>\nstartxref\n\(table)\n%%EOF\n".utf8)
    }
}

/// Drawing commands that belong together, with the things they use.
final class PDFCanvas {
    let file: PDFFile
    private(set) var content = ""
    private var used: [String: [String]] = [:]

    init(_ file: PDFFile) { self.file = file }

    static func text(_ number: Double) -> String {
        guard number.isFinite else { return "0" }
        let rounded = (number * 100_000).rounded() / 100_000
        return rounded == rounded.rounded() && abs(rounded) < 1e9 ? "\(Int(rounded))" : String(format: "%.5f", rounded)
    }
    static func text(_ numbers: [Double]) -> String { numbers.map(text).joined(separator: " ") }

    func add(_ command: String) { content += command + "\n" }

    /// Gives an object a name on this canvas.
    func name(_ kind: String, _ value: String) -> String {
        let number = used[kind, default: []].firstIndex(of: value) ?? { used[kind, default: []].append(value); return used[kind]!.count - 1 }()
        return "/\(kind.prefix(2))\(number)"
    }

    var resources: String {
        "<< " + used.sorted { $0.key < $1.key }.map { kind, values in
            "/\(kind) << " + values.enumerated().map { "/\(kind.prefix(2))\($0.offset) \($0.element)" }.joined(separator: " ") + " >>"
        }.joined(separator: " ") + " >>"
    }

    /// Everything on this canvas as one thing that others can draw.
    func form(gray: Bool = false) -> Int {
        file.add("/Type /XObject /Subtype /Form /BBox [-100000 -100000 100000 100000] /Resources \(resources) "
            + "/Group << /S /Transparency /I true /CS /\(gray ? "DeviceGray" : "DeviceRGB") >>", stream: Data(content.utf8))
    }

    func draw(form: Int) { add(name("XObject", "\(form) 0 R") + " Do") }

    /// Draws `body` as one picture with an opacity and a mask.
    func group(opacity: Double = 1, mask: (form: Int, isAlpha: Bool)? = nil, _ body: (PDFCanvas) throws -> Void) rethrows {
        let inner = PDFCanvas(file)
        try body(inner)
        add("q")
        set(fill: opacity, stroke: opacity, mask: mask)
        draw(form: inner.form())
        add("Q")
    }

    func set(fill: Double = 1, stroke: Double = 1, mask: (form: Int, isAlpha: Bool)? = nil) {
        guard fill < 1 || stroke < 1 || mask != nil else { return }
        let soft = mask.map { " /SMask << /S /\($0.isAlpha ? "Alpha" : "Luminosity") /G \($0.form) 0 R >>" } ?? ""
        add(name("ExtGState", "<< /ca \(Self.text(fill)) /CA \(Self.text(stroke))\(soft) >>") + " gs")
    }

    /// Adds a PNG or JPEG that fills the square from 0 to 1.
    func image(_ data: Data) -> Bool {
        guard let picture = PNGPicture(data) else {
            guard let (width, height, parts) = Self.jpegSize(data) else { return false }
            let space = [1: "DeviceGray", 3: "DeviceRGB"][parts] ?? "DeviceCMYK"
            let object = file.add("/Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /\(space) /BitsPerComponent 8 /Filter /DCTDecode", stream: data)
            draw(form: object)
            return true
        }
        let size = "/Type /XObject /Subtype /Image /Width \(picture.width) /Height \(picture.height) /BitsPerComponent 8"
        let alpha = file.add(size + " /ColorSpace /DeviceGray", stream: picture.alpha)
        draw(form: file.add(size + " /ColorSpace /DeviceRGB /SMask \(alpha) 0 R", stream: picture.colors))
        return true
    }

    static func jpegSize(_ data: Data) -> (Int, Int, Int)? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: [0xff, 0xd8]) else { return nil }
        var index = 2
        while index + 9 < bytes.count, bytes[index] == 0xff {
            let kind = bytes[index + 1], length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if (0xc0...0xcf).contains(kind), ![0xc4, 0xc8, 0xcc].contains(kind) {
                return (Int(bytes[index + 7]) << 8 | Int(bytes[index + 8]), Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]), Int(bytes[index + 9]))
            }
            index += 2 + length
        }
        return nil
    }
}

/// The colours and the opacity of a PNG's points. Interlaced pictures aren't read.
struct PNGPicture {
    let width: Int, height: Int
    private(set) var colors = Data(), alpha = Data()

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 33, bytes.starts(with: [0x89, 0x50, 0x4e, 0x47]) else { return nil }
        func number(_ place: Int) -> Int { bytes[place..<(place + 4)].reduce(0) { $0 << 8 | Int($1) } }
        width = number(16)
        height = number(20)
        let depth = Int(bytes[24]), kind = bytes[25]
        guard bytes[28] == 0, width > 0, height > 0, width <= 8192, height <= 8192,
              let channels = [0: 1, 2: 3, 3: 1, 4: 2, 6: 4][kind], [1, 2, 4, 8, 16].contains(depth) else { return nil }
        var packed = Data(), palette: [UInt8] = [], clear: [UInt8] = [], index = 8
        while index + 12 <= bytes.count {
            let length = number(index), start = index + 8
            guard length >= 0, start + length + 4 <= bytes.count else { return nil }
            switch String(decoding: bytes[(index + 4)..<start], as: UTF8.self) {
            case "IDAT": packed += bytes[start..<(start + length)]
            case "PLTE": palette = Array(bytes[start..<(start + length)])
            case "tRNS": clear = Array(bytes[start..<(start + length)])
            default: break
            }
            index = start + length + 4
        }
        let row = (width * channels * depth + 7) / 8, step = max(1, channels * depth / 8)
        // The first two bytes only say how the rest is packed.
        guard packed.count > 6, let raw = try? Inflate.decode(Data(packed.dropFirst(2)), limit: (row + 1) * height + 1), raw.count >= (row + 1) * height else { return nil }
        let input = [UInt8](raw)
        var last = [UInt8](repeating: 0, count: row), color = [UInt8](), opacity = [UInt8]()
        color.reserveCapacity(width * height * 3)
        opacity.reserveCapacity(width * height)
        for y in 0..<height {
            let start = y * (row + 1), filter = input[start]
            var line = Array(input[(start + 1)..<(start + 1 + row)])
            for x in 0..<row {
                let a = x >= step ? Int(line[x - step]) : 0, b = Int(last[x]), c = x >= step ? Int(last[x - step]) : 0
                let guess: Int
                switch filter {
                case 0: guess = 0
                case 1: guess = a
                case 2: guess = b
                case 3: guess = (a + b) / 2
                case 4:
                    let p = a + b - c, pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    guess = pa <= pb && pa <= pc ? a : pb <= pc ? b : c
                default: return nil
                }
                line[x] = UInt8(truncatingIfNeeded: Int(line[x]) + guess)
            }
            last = line
            func sample(_ index: Int) -> UInt8 {
                if depth == 8 { return line[index] }
                if depth == 16 { return line[index * 2] }
                let bit = index * depth
                return line[bit / 8] >> UInt8(8 - depth - bit % 8) & UInt8(1 << depth - 1)
            }
            let full = UInt8(depth < 8 ? 255 / (1 << depth - 1) : 1)
            for x in 0..<width {
                switch kind {
                case 3:
                    let entry = Int(sample(x))
                    guard entry * 3 + 2 < palette.count else { return nil }
                    color += palette[(entry * 3)..<(entry * 3 + 3)]
                    opacity.append(entry < clear.count ? clear[entry] : 255)
                case 0, 4:
                    let gray = sample(x * channels) * full
                    color += [gray, gray, gray]
                    let isClear = kind == 0 && clear.count == 2 && Int(sample(x)) == (depth == 16 ? Int(clear[0]) : Int(clear[1]))
                    opacity.append(kind == 4 ? sample(x * 2 + 1) : isClear ? 0 : 255)
                default:
                    let point = [sample(x * channels), sample(x * channels + 1), sample(x * channels + 2)]
                    color += point
                    let isClear = kind == 2 && clear.count == 6 && point == (depth == 16 ? [clear[0], clear[2], clear[4]] : [clear[1], clear[3], clear[5]])
                    opacity.append(kind == 6 ? sample(x * 4 + 3) : isClear ? 0 : 255)
                }
            }
        }
        (colors, alpha) = (Data(color), Data(opacity))
    }
}
