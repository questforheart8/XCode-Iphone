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

        let files = CPIOReader(root: folder, check: check)
        var position = content.lowerBound + 12, size = chunkSize
        while size == chunkSize, !files.isFinished {
            if isCancelled() { throw CancellationError() }
            size = try read(8).big64(0)
            let packedSize = try read(8).big64(0)
            guard size <= chunkSize, packedSize <= 1 << 28 else { throw ArchiveError.damaged("a chunk is too large") }
            try scoped {
                let packed = try read(Int(packedSize))
                let isXZ = packed.starts(with: [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00])
                let chunk = isXZ ? try decompress(packed, Int(size)) : packed
                guard chunk.count == Int(size) else { throw ArchiveError.damaged("a chunk has the wrong size") }
                try files.add(chunk)
            }
            position += 16 + packedSize
            progress(min(1, Double(position - content.lowerBound) / Double(content.upperBound - content.lowerBound)))
        }
        try files.finish()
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
final class CPIOReader {
    private let root: URL
    private let fm = FileManager.default
    private var buffer = Data()
    private var sawSDK = false
    private(set) var isFinished = false

    private var current: (target: URL?, kind: Int, remaining: Int, handle: FileHandle?, link: Data, depth: Int, identity: String?)?
    /// Files with several names. The body comes with one of them, and the others are empty. Which one is up to the archive.
    private var hardLinks: [String: URL] = [:], waiting: [String: [URL]] = [:]

    /// Called with the SDK's description as soon as it is there, long before the end of the archive.
    private let check: (URL) throws -> Void

    init(root: URL, check: @escaping (URL) throws -> Void = { _ in }) { (self.root, self.check) = (root, check) }

    static let sdkMarker = "/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/"
    static let toolchainMarker = "/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/"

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
        buffer = buffer.subdata(in: buffer.startIndex + used..<buffer.endIndex)
    }

    func finish() throws {
        guard isFinished || (buffer.isEmpty && current == nil) else { throw ArchiveError.damaged("it ends early") }
        guard sawSDK else { throw ArchiveError.noSDK }
    }

    /// Handles one header or one piece of a file. Returns false when more data is needed.
    private func step(_ used: inout Int) throws -> Bool {
        let available = buffer.count - used
        if var file = current {
            let count = min(file.remaining, available)
            if count > 0, file.target != nil {
                let start = buffer.startIndex + used
                let piece = buffer[start..<start + count]
                if file.kind == 0o120000 { file.link += piece } else { try file.handle?.write(contentsOf: piece) }
            }
            used += count
            file.remaining -= count
            current = file
            guard file.remaining == 0 else { return false }
            try close(file)
            current = nil
            return true
        }

        guard !isFinished, available >= 76 else { return false }
        guard text(used, 6) == "070707" else { throw ArchiveError.damaged("the archive inside is invalid") }
        let mode = try octal(used + 18, 6), links = try octal(used + 36, 6)
        let nameSize = try octal(used + 59, 6), size = try octal(used + 65, 11)
        guard nameSize > 0 else { throw ArchiveError.damaged("a file name is missing") }
        guard available >= 76 + nameSize else { return false }
        let identity = text(used + 6, 12)
        let path = text(used + 76, nameSize - 1)
        used += 76 + nameSize
        if path == "TRAILER!!!" {
            isFinished = true
            return false
        }

        // Everything is read to the end, because nothing says that all of the SDK's files are next to each other.
        try open(path, kind: mode & 0o170000, size: size, link: links > 1 ? identity : nil)
        return true
    }

    private func open(_ path: String, kind: Int, size: Int, link: String?) throws {
        guard let place = Self.destination(for: path) else {
            current = (nil, kind, size, nil, Data(), 0, nil)
            return
        }
        guard !place.split(separator: "/").contains("..") else { throw ArchiveError.damaged("a file path is unsafe") }
        if place == "iPhoneOS.sdk/SDKSettings.json" { sawSDK = true }
        let target = root.appendingPathComponent(place)
        var handle: FileHandle?
        switch kind {
        case 0o040000:
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
        case 0o100000:
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if size == 0, let link, let original = hardLinks[link] {
                try fm.copyItem(at: original, to: target)
            } else {
                guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                if let link { if size > 0 { hardLinks[link] = target } else { waiting[link, default: []].append(target) } }
                handle = size > 0 ? try FileHandle(forWritingTo: target) : nil
            }
        case 0o120000:
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        default: break
        }
        current = (target, kind, size, handle, Data(), place.split(separator: "/").count - 1, size > 0 ? link : nil)
    }

    private func close(_ file: (target: URL?, kind: Int, remaining: Int, handle: FileHandle?, link: Data, depth: Int, identity: String?)) throws {
        try file.handle?.close()
        if let target = file.target, let identity = file.identity, let empty = waiting.removeValue(forKey: identity) {
            for place in empty {
                try fm.removeItem(at: place)
                try fm.copyItem(at: target, to: place)
            }
        }
        if let target = file.target, target.path == root.appendingPathComponent("iPhoneOS.sdk/SDKSettings.json").path { try check(target) }
        guard file.kind == 0o120000, let target = file.target else { return }
        let destination = String(decoding: file.link, as: UTF8.self)
        // A link must stay inside the SDK.
        var depth = file.depth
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
