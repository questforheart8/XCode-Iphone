import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(Compression)
import Compression
#endif

/// Takes the iOS SDK out of an Xcode `.xip` without unpacking the rest of Xcode.
///
/// A `.xip` is a XAR file. Its `Content` entry is "pbzx": a row of XZ-compressed chunks that together make one
/// long CPIO archive. It has no index, so everything before the SDK has to be read and thrown away.
/// The way through the formats follows xtool-iOS-port's MIT-licensed importer (see NOTICE.md).
public struct XcodeArchive {
    public typealias Decompress = (_ xz: Data, _ size: Int) throws -> Data

    private let file: FileHandle
    private let decompress: Decompress

    public init(_ url: URL, decompress: @escaping Decompress = XcodeArchive.systemDecompress) throws {
        file = try FileHandle(forReadingFrom: url)
        self.decompress = decompress
    }

    /// Writes `iPhoneOS.sdk` and `lib` into `folder`. `progress` gets a value from 0 to 1. `check` gets the SDK's
    /// description early, and stops everything by throwing.
    public func extractSDK(to folder: URL, check: @escaping (URL) throws -> Void = { _ in }, isCancelled: () -> Bool = { false }, progress: (Double) -> Void) throws {
        defer { try? file.close() }
        let content = try contentRange()
        try file.seek(toOffset: content.lowerBound)
        guard try read(4) == Data("pbzx".utf8) else { throw ArchiveError.unsupported("it is not an Xcode download") }
        let chunkSize = try read(8).big64(0)
        guard chunkSize > 0, chunkSize <= 1 << 28 else { throw ArchiveError.damaged("the chunk size is invalid") }

        let files = CPIOReader(root: folder, chunkSize: Int(chunkSize), check: check)
        var position = content.lowerBound + 12, size = chunkSize
        var chunks: [UInt64] = []
        while size == chunkSize, !files.isFinished {
            chunks.append(position)
            if isCancelled() { throw CancellationError() }
            size = try read(8).big64(0)
            let packedSize = try read(8).big64(0)
            guard size <= chunkSize, packedSize <= 1 << 28 else { throw ArchiveError.damaged("a chunk is too large") }
            try scoped { try files.add(try unpack(packedSize, size)) }
            position += 16 + packedSize
            progress(min(1, Double(position - content.lowerBound) / Double(content.upperBound - content.lowerBound)) * 0.9)
        }
        // Shared files come last, straight from the chunks that hold their content.
        var open: (number: Int, data: Data)?
        try files.finish(isCancelled: isCancelled, progress: { progress(0.9 + $0 * 0.1) }) { number in
            if let open, open.number == number { return open.data }
            guard number < chunks.count else { throw ArchiveError.damaged("it ends early") }
            open = nil
            try scoped {
                try file.seek(toOffset: chunks[number])
                let size = try read(8).big64(0), packedSize = try read(8).big64(0)
                open = (number, try unpack(packedSize, size))
            }
            return open?.data ?? Data()
        }
        progress(1)
    }

    /// Reads one chunk's content from where the file is now.
    private func unpack(_ packedSize: UInt64, _ size: UInt64) throws -> Data {
        let packed = try read(Int(packedSize))
        let chunk = packed.starts(with: [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00]) ? try decompress(packed, Int(size)) : packed
        guard chunk.count == Int(size) else { throw ArchiveError.damaged("a chunk has the wrong size") }
        return chunk
    }

    /// Frees each chunk's memory straight away on Apple systems, where Foundation holds on to it.
    private func scoped(_ body: () throws -> Void) throws {
        #if canImport(Darwin)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }

    private func read(_ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        guard let data = try file.read(upToCount: count), data.count == count else {
            throw ArchiveError.damaged("it ends early. Download it again")
        }
        return data
    }

    private func contentRange() throws -> Range<UInt64> {
        try file.seek(toOffset: 0)
        let header = try read(28)
        guard header.prefix(4) == Data("xar!".utf8) else { throw ArchiveError.unsupported("it is not an .xip file") }
        let headerSize = UInt64(header[4]) << 8 | UInt64(header[5])
        let packedSize = header.big64(8), size = header.big64(16)
        guard headerSize >= 28, packedSize > 6, packedSize < 1 << 26, size < 1 << 28 else {
            throw ArchiveError.damaged("its table of contents is invalid")
        }
        try file.seek(toOffset: headerSize)
        // zlib wraps DEFLATE data in a 2-byte header and a 4-byte checksum.
        let table = try Inflate.decode(try read(Int(packedSize)).dropFirst(2), limit: Int(size))
        let finder = ContentFinder()
        let parser = XMLParser(data: table)
        parser.delegate = finder
        _ = parser.parse()
        guard let offset = finder.offset, let length = finder.length, length > 12 else {
            throw ArchiveError.unsupported("it is not an Xcode download")
        }
        let start = headerSize + packedSize + offset
        return start..<start + length
    }

    public static func systemDecompress(_ xz: Data, size: Int) throws -> Data {
        #if canImport(Compression)
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { target in
            xz.withUnsafeBytes { source in
                compression_decode_buffer(
                    target.bindMemory(to: UInt8.self).baseAddress!, size,
                    source.bindMemory(to: UInt8.self).baseAddress!, xz.count, nil, COMPRESSION_LZMA)
            }
        }
        guard written == size else { throw ArchiveError.damaged("a chunk can't be decompressed") }
        return output
        #else
        throw ArchiveError.unsupported("this system has no XZ support")
        #endif
    }
}

/// Finds where the file named `Content` is stored, in a XAR table of contents.
private final class ContentFinder: NSObject, XMLParserDelegate {
    private(set) var offset: UInt64?, length: UInt64?
    private var path: [String] = [], text = "", name = "", start: UInt64?, count: UInt64?

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        path.append(element)
        text = ""
        if element == "file" { (name, start, count) = ("", nil, nil) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch path.suffix(3).joined(separator: "/") {
        case let place where place.hasSuffix("file/name"): name = value
        case "file/data/offset": start = UInt64(value)
        case "file/data/length": count = UInt64(value)
        default: break
        }
        if element == "file", name == "Content" { (offset, length) = (start, count) }
        path.removeLast()
        text = ""
    }
}

/// Reads a CPIO archive ("odc" format) piece by piece, and writes only the files a build needs.
///
/// Xcode has thousands of files with several names, mostly one for each platform. Apple's archive holds the content only
/// with the first name. The others have the same number and size, but filler instead: "NULLcanary" and then zeros.
/// So a file of the iOS SDK can have its content in the part of another platform.
final class CPIOReader {
    private struct Identity: Hashable { let number: String, size: Int }
    private struct Body { let start: Int, name: Int }
    private struct Entry {
        var target: URL?, place = "", kind: Int, remaining: Int, handle: FileHandle?
        var identity: Identity, start: Int, name: Int
        /// The first bytes of a file, or all of a link.
        var head = Data()
    }

    private let root: URL, chunkSize: Int
    private let fm = FileManager.default
    private var buffer = Data()
    /// Where `buffer` starts in the whole archive.
    private var base = 0
    private var sawSDK = false
    private(set) var isFinished = false
    private var current: Entry?
    /// Where the content of every file in Xcode is. Numbers can repeat in a large archive, so there can be more than one.
    private var bodies: [Identity: [Body]] = [:]
    /// Files of the SDK that had only filler.
    private var shared: [Entry] = []

    /// Called with the SDK's description as soon as it is there, long before the end of the archive.
    private let check: (URL) throws -> Void

    init(root: URL, chunkSize: Int = 1 << 24, check: @escaping (URL) throws -> Void = { _ in }) {
        (self.root, self.chunkSize, self.check) = (root, chunkSize, check)
    }

    static let sdkMarker = "/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/"
    static let toolchainMarker = "/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/"
    private static let settings = "iPhoneOS.sdk/SDKSettings.json"

    /// Whether this is the start of the filler that stands for a shared file's content.
    static func isFiller(_ head: Data, size: Int) -> Bool {
        let filler = Data("NULLcanary".utf8).prefix(size)
        return filler.count >= 4 && head.starts(with: filler) && head.dropFirst(10).allSatisfy { $0 == 0 || $0 == 0x20 }
    }

    /// Where a file from Xcode goes, or nil if a build doesn't need it.
    static func destination(for path: String) -> String? {
        if let range = path.range(of: sdkMarker) {
            let inside = path[range.upperBound...]
            return inside.isEmpty || inside.hasPrefix("usr/share/") ? nil : "iPhoneOS.sdk/" + inside
        }
        guard let range = path.range(of: toolchainMarker) else { return nil }
        let inside = path[range.upperBound...]
        let name = (path as NSString).lastPathComponent
        // Swift features that older iOS versions lack.
        if inside.hasPrefix("swift/iphoneos/libswiftCompatibility"), name.hasSuffix(".a") { return "lib/" + name }
        return nil
    }

    func add(_ data: Data) throws {
        guard !isFinished else { return }
        buffer.append(data)
        var used = 0
        while try step(&used) {}
        base += used
        buffer = buffer.subdata(in: buffer.startIndex + used..<buffer.endIndex)
    }

    /// Fills the shared files. `chunk` gives a part of the archive by its number, each `chunkSize` long.
    func finish(isCancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }, chunk: (Int) throws -> Data) throws {
        guard isFinished || (buffer.isEmpty && current == nil) else { throw ArchiveError.damaged("it ends early") }
        guard sawSDK else { throw ArchiveError.noSDK }
        var missing: [String] = [], work: [(entry: Entry, start: Int)] = []
        for entry in shared {
            let found = bodies[entry.identity] ?? []
            // With a repeated number, only the file's own name says which one it is.
            let named = found.filter { $0.name == entry.name }
            if let body = named.last(where: { $0.start < entry.start }) ?? named.first ?? (found.count == 1 ? found[0] : nil) {
                work.append((entry, body.start))
            } else { missing.append(entry.place) }
        }
        guard missing.isEmpty else { throw ArchiveError.incompleteSDK(missing) }
        // In the archive's order, so each chunk is unpacked once.
        for (index, item) in work.sorted(by: { $0.start < $1.start }).enumerated() {
            if isCancelled() { throw CancellationError() }
            guard let target = item.entry.target else { continue }
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            var position = item.start
            let end = position + item.entry.identity.size
            while position < end {
                let data = try chunk(position / chunkSize), offset = position % chunkSize
                let count = min(end - position, data.count - offset)
                guard count > 0 else { throw ArchiveError.damaged("it ends early") }
                try handle.write(contentsOf: data[data.startIndex + offset..<data.startIndex + offset + count])
                position += count
            }
            if item.entry.place == Self.settings { try check(target) }
            progress(Double(index + 1) / Double(work.count))
        }
    }

    /// Handles one header or one piece of a file. Returns false when more data is needed.
    private func step(_ used: inout Int) throws -> Bool {
        let available = buffer.count - used
        if var entry = current {
            // Without this, the buffer would be copied for every piece.
            current = nil
            let count = min(entry.remaining, available), start = buffer.startIndex + used
            let piece = buffer[start..<start + count]
            if entry.kind == 0o120000 {
                if entry.target != nil { entry.head += piece }
            } else {
                if entry.head.count < 32 { entry.head += piece.prefix(32 - entry.head.count) }
                if count > 0 { try entry.handle?.write(contentsOf: piece) }
            }
            used += count
            entry.remaining -= count
            guard entry.remaining == 0 else {
                current = entry
                return false
            }
            try close(entry)
            return true
        }

        guard !isFinished, available >= 76 else { return false }
        guard text(used, 6) == "070707" else { throw ArchiveError.damaged("the archive inside is invalid") }
        let mode = try octal(used + 18, 6), nameSize = try octal(used + 59, 6), size = try octal(used + 65, 11)
        guard nameSize > 0 else { throw ArchiveError.damaged("a file name is missing") }
        guard available >= 76 + nameSize else { return false }
        let identity = Identity(number: text(used + 6, 12), size: size)
        let path = text(used + 76, nameSize - 1)
        used += 76 + nameSize
        if path == "TRAILER!!!" {
            isFinished = true
            return false
        }
        // Everything is read to the end, because nothing says that all of the SDK's files are next to each other.
        current = try open(path, Entry(target: nil, kind: mode & 0o170000, remaining: size, handle: nil, identity: identity, start: base + used,
                                       name: (path as NSString).lastPathComponent.hashValue))
        return true
    }

    private func open(_ path: String, _ new: Entry) throws -> Entry {
        guard let place = Self.destination(for: path) else { return new }
        guard !place.split(separator: "/").contains("..") else { throw ArchiveError.damaged("a file path is unsafe") }
        if place == Self.settings { sawSDK = true }
        let target = root.appendingPathComponent(place)
        var entry = new
        (entry.target, entry.place) = (target, place)
        switch entry.kind {
        case 0o040000:
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
        case 0o100000:
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            entry.handle = entry.remaining > 0 ? try FileHandle(forWritingTo: target) : nil
        case 0o120000:
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        default: break
        }
        return entry
    }

    private func close(_ entry: Entry) throws {
        try entry.handle?.close()
        if entry.kind == 0o100000, entry.identity.size > 0 {
            guard !Self.isFiller(entry.head, size: entry.identity.size) else {
                if entry.target != nil { shared.append(entry) }
                return
            }
            bodies[entry.identity, default: []].append(Body(start: entry.start, name: entry.name))
        }
        guard let target = entry.target else { return }
        if entry.place == Self.settings { try check(target) }
        guard entry.kind == 0o120000 else { return }
        let destination = String(decoding: entry.head, as: UTF8.self)
        // A link must stay inside the SDK.
        var depth = entry.place.split(separator: "/").count - 1
        for part in destination.split(separator: "/") where part != "." {
            depth += part == ".." ? -1 : 1
            guard depth > 0 else { return }
        }
        guard !destination.hasPrefix("/") else { return }
        try fm.createSymbolicLink(atPath: target.path, withDestinationPath: destination)
    }

    private func text(_ offset: Int, _ count: Int) -> String {
        let start = buffer.startIndex + offset
        return String(decoding: buffer[start..<start + count], as: UTF8.self)
    }

    private func octal(_ offset: Int, _ count: Int) throws -> Int {
        let digits = text(offset, count)
        // `Int` would also take a sign.
        guard digits.utf8.allSatisfy({ (0x30...0x37).contains($0) }), let value = Int(digits, radix: 8) else {
            throw ArchiveError.damaged("the archive inside is invalid")
        }
        return value
    }
}
