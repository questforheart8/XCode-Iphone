import Foundation

/// Opens zip files, such as projects downloaded from GitHub.
public enum Unzip {
    /// Unpacks into `folder`, and returns the project folder: the only top-level folder if there is one.
    public static func unpack(_ archive: URL, to folder: URL) throws -> URL {
        let fm = FileManager.default
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        for entry in try entries(data) {
            let parts = entry.name.split(separator: "/").map(String.init)
            // Never write outside the folder, and skip the extra files macOS adds.
            guard !entry.name.hasPrefix("/"), !parts.contains(".."), !entry.name.contains("\0") else {
                throw ArchiveError.unsupported("it has an unsafe file path")
            }
            guard let first = parts.first, first != "__MACOSX", !entry.isSymlink else { continue }
            let target = parts.reduce(folder) { $0.appendingPathComponent($1) }
            if entry.name.hasSuffix("/") {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try body(of: entry, in: data).write(to: target)
            }
        }
        let top = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles])
        if top.count == 1, try top[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { return top[0] }
        return folder
    }

    private struct Entry {
        let name: String, method: Int, checksum: UInt32, packedSize: Int, size: Int, offset: Int, isSymlink: Bool
    }

    private static func entries(_ data: Data) throws -> [Entry] {
        let minimum = 22
        guard data.count >= minimum else { throw ArchiveError.unsupported("it is not a zip file") }
        let lowest = max(0, data.count - minimum - 0xffff)
        guard let end = stride(from: data.count - minimum, through: lowest, by: -1)
            .first(where: { data.little32($0) == 0x0605_4b50 }) else {
            throw ArchiveError.unsupported("it is not a zip file")
        }
        let count = data.little16(end + 10)
        var offset = Int(data.little32(end + 16))
        guard count != 0xffff, offset != 0xffff_ffff else { throw ArchiveError.unsupported("the zip is too large") }

        return try (0..<count).map { _ in
            guard offset + 46 <= data.count, data.little32(offset) == 0x0201_4b50 else {
                throw ArchiveError.damaged("the zip's file list is broken")
            }
            let nameLength = data.little16(offset + 28)
            let next = offset + 46 + nameLength + data.little16(offset + 30) + data.little16(offset + 32)
            guard next <= data.count else { throw ArchiveError.damaged("the zip's file list is broken") }
            guard data.little16(offset + 8) & 1 == 0 else { throw ArchiveError.unsupported("it has a password") }
            let start = data.startIndex + offset + 46
            defer { offset = next }
            return Entry(
                name: String(decoding: data[start..<start + nameLength], as: UTF8.self),
                method: data.little16(offset + 10), checksum: data.little32(offset + 16),
                packedSize: Int(data.little32(offset + 20)), size: Int(data.little32(offset + 24)),
                offset: Int(data.little32(offset + 42)),
                isSymlink: data.little32(offset + 38) >> 16 & 0o170000 == 0o120000)
        }
    }

    private static func body(of entry: Entry, in data: Data) throws -> Data {
        guard entry.offset + 30 <= data.count, data.little32(entry.offset) == 0x0403_4b50 else {
            throw ArchiveError.damaged("\(entry.name) is missing")
        }
        let start = entry.offset + 30 + data.little16(entry.offset + 26) + data.little16(entry.offset + 28)
        guard start + entry.packedSize <= data.count else { throw ArchiveError.damaged("\(entry.name) is cut short") }
        let packed = data.subdata(in: data.startIndex + start..<data.startIndex + start + entry.packedSize)
        let result: Data
        switch entry.method {
        case 0: result = packed
        case 8: result = try Inflate.decode(packed, limit: entry.size)
        default: throw ArchiveError.unsupported("\(entry.name) uses a compression that isn't supported")
        }
        guard result.count == entry.size, Zip.crc32(result) == entry.checksum else {
            throw ArchiveError.damaged("\(entry.name) doesn't match its checksum")
        }
        return result
    }
}

extension Data {
    func little16(_ offset: Int) -> Int { Int(self[startIndex + offset]) | Int(self[startIndex + offset + 1]) << 8 }
    func little32(_ offset: Int) -> UInt32 { UInt32(little16(offset)) | UInt32(little16(offset + 2)) << 16 }
    func big64(_ offset: Int) -> UInt64 {
        (0..<8).reduce(0) { $0 << 8 | UInt64(self[startIndex + offset + $1]) }
    }
}
