import Foundation

public enum ArchiveError: Error, Equatable, LocalizedError {
    case damaged(String)
    case unsupported(String)
    case noSDK
    case wrongSDK(found: String, needed: String)
    case incompleteSDK([String])
    case noSpace(free: Int64, needed: Int64)

    public var errorDescription: String? {
        switch self {
        case .damaged(let what): return "The file is damaged or incomplete: \(what)."
        case .unsupported(let what): return "This file can't be opened: \(what)."
        case .noSDK: return "This Xcode download doesn't contain an iOS SDK."
        case .wrongSDK(let found, let needed):
            return "This Xcode has the iOS \(found) SDK. Xphone needs iOS \(needed), from Xcode 26.5."
        case .incompleteSDK(let parts): 
            let more = parts.count > 8 ? " and \(parts.count - 8) more" : ""
            return "The SDK isn't complete. Choose the Xcode download again. Missing or damaged: \(parts.prefix(8).joined(separator: ", "))\(more)."
        case .noSpace(let free, let needed):
            func text(_ size: Int64) -> String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
            return "The iPhone has \(text(free)) free. The iOS SDK needs about \(text(needed))."
        }
    }
}

/// Decompresses raw DEFLATE data, the format inside zip files and Xcode's table of contents.
struct Inflate {
    private let input: [UInt8]
    private var position = 0, bits: UInt32 = 0, bitCount: UInt32 = 0
    private var output: [UInt8] = []
    private let limit: Int

    /// `limit` stops a damaged or hostile file from filling the memory.
    static func decode(_ data: Data, limit: Int) throws -> Data {
        var inflate = Inflate(input: [UInt8](data), limit: limit)
        return try inflate.run()
    }

    private init(input: [UInt8], limit: Int) {
        self.input = input
        self.limit = limit
        output.reserveCapacity(min(limit, 1 << 20))
    }

    private struct Huffman {
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int]

        init(_ lengths: [Int]) {
            for length in lengths { counts[length] += 1 }
            counts[0] = 0
            var offsets = [Int](repeating: 0, count: 17)
            for length in 1...15 { offsets[length + 1] = offsets[length] + counts[length] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (symbol, length) in lengths.enumerated() where length > 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83,
                                     99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra: [UInt32] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4,
                                                5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
                                       1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let codeOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    private static let fixed = (
        Huffman((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 }),
        Huffman([Int](repeating: 5, count: 30)))

    private mutating func take(_ count: UInt32) throws -> Int {
        while bitCount < count {
            guard position < input.count else { throw ArchiveError.damaged("the data ends early") }
            bits |= UInt32(input[position]) << bitCount
            position += 1
            bitCount += 8
        }
        let value = bits & ((1 << count) - 1)
        bits >>= count
        bitCount -= count
        return Int(value)
    }

    private mutating func symbol(_ table: Huffman) throws -> Int {
        var code = 0, first = 0, index = 0
        for length in 1...15 {
            code |= try take(1)
            let count = table.counts[length]
            if code - count < first { return table.symbols[index + code - first] }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        throw ArchiveError.damaged("a compression code is invalid")
    }

    private mutating func run() throws -> Data {
        var last = false
        while !last {
            last = try take(1) == 1
            switch try take(2) {
            case 0:
                bits = 0
                bitCount = 0
                guard position + 4 <= input.count else { throw ArchiveError.damaged("the data ends early") }
                let count = Int(input[position]) | Int(input[position + 1]) << 8
                position += 4
                guard position + count <= input.count, output.count + count <= limit else {
                    throw ArchiveError.damaged("a stored block is too long")
                }
                output += input[position..<position + count]
                position += count
            case 1: try block(Self.fixed.0, Self.fixed.1)
            case 2:
                let literals = try take(5) + 257, distances = try take(5) + 1, codes = try take(4) + 4
                var codeLengths = [Int](repeating: 0, count: 19)
                for index in 0..<codes { codeLengths[Self.codeOrder[index]] = try take(3) }
                let table = Huffman(codeLengths)
                var lengths: [Int] = []
                while lengths.count < literals + distances {
                    switch try symbol(table) {
                    case 16:
                        guard let previous = lengths.last else { throw ArchiveError.damaged("a code table is invalid") }
                        lengths += [Int](repeating: previous, count: 3 + (try take(2)))
                    case 17: lengths += [Int](repeating: 0, count: 3 + (try take(3)))
                    case 18: lengths += [Int](repeating: 0, count: 11 + (try take(7)))
                    case let length: lengths.append(length)
                    }
                }
                guard lengths.count == literals + distances else { throw ArchiveError.damaged("a code table is invalid") }
                try block(Huffman(Array(lengths[..<literals])), Huffman(Array(lengths[literals...])))
            default: throw ArchiveError.damaged("a block type is invalid")
            }
        }
        return Data(output)
    }

    private mutating func block(_ literals: Huffman, _ distances: Huffman) throws {
        while true {
            let code = try symbol(literals)
            if code < 256 {
                guard output.count < limit else { throw ArchiveError.damaged("it is larger than it says") }
                output.append(UInt8(code))
            } else if code == 256 {
                return
            } else {
                guard code - 257 < Self.lengthBase.count else { throw ArchiveError.damaged("a length is invalid") }
                let length = Self.lengthBase[code - 257] + (try take(Self.lengthExtra[code - 257]))
                let place = try symbol(distances)
                guard place < Self.distanceBase.count else { throw ArchiveError.damaged("a distance is invalid") }
                let distance = Self.distanceBase[place] + (try take(place < 4 ? 0 : UInt32(place / 2 - 1)))
                guard distance <= output.count, output.count + length <= limit else {
                    throw ArchiveError.damaged("a copy is out of range")
                }
                for _ in 0..<length { output.append(output[output.count - distance]) }
            }
        }
    }
}
