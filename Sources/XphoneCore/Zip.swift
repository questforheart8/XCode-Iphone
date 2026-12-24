import Foundation

/// Writes an uncompressed zip, one file at a time. An IPA is a zip with a `Payload` folder.
enum Zip {
    static func pack(folder: URL, as rootName: String, executables: Set<String>, to output: URL) throws {
        let fm = FileManager.default
        guard fm.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }

        var directory = Data()
        var offset = 0, count = 0
        func add(_ name: String, _ body: Data, mode: UInt32) throws {
            let nameBytes = Data(name.utf8)
            guard offset + body.count < 0xffff_ffff, count < 0xffff else { throw CocoaError(.fileWriteOutOfSpace) }
            var common = Data()
            common.append16(20)       // version needed
            common.append16(0x0800)   // names are UTF-8
            common.append16(0)        // stored, not compressed
            common.append16(0)        // time
            common.append16(0x21)     // date: 1 January 1980, so equal inputs give equal files
            common.append32(crc32(body))
            common.append32(UInt32(body.count))
            common.append32(UInt32(body.count))
            common.append16(UInt16(nameBytes.count))
            common.append16(0)        // extra field

            var local = Data()
            local.append32(0x0403_4b50)
            local += common + nameBytes
            try handle.write(contentsOf: local)
            try handle.write(contentsOf: body)

            directory.append32(0x0201_4b50)
            directory.append16(0x0314)  // made on Unix, so installers read the file mode
            directory += common
            directory.append16(0)       // comment
            directory.append16(0)       // disk
            directory.append16(0)       // internal attributes
            directory.append32(mode << 16 | (name.hasSuffix("/") ? 0x10 : 0))
            directory.append32(UInt32(offset))
            directory += nameBytes
            offset += local.count + body.count
            count += 1
        }

        func walk(_ url: URL, _ name: String) throws {
            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try add(name + "/", Data(), mode: 0o040755)
                for child in try fm.contentsOfDirectory(atPath: url.path).sorted() {
                    try walk(url.appendingPathComponent(child), name + "/" + child)
                }
            } else {
                let mode: UInt32 = executables.contains(url.lastPathComponent) ? 0o100755 : 0o100644
                try add(name, Data(contentsOf: url, options: .mappedIfSafe), mode: mode)
            }
        }
        try walk(folder, rootName)

        var end = directory
        end.append32(0x0605_4b50)
        end.append32(0)
        end.append16(UInt16(count))
        end.append16(UInt16(count))
        end.append32(UInt32(directory.count))
        end.append32(UInt32(offset))
        end.append16(0)
        try handle.write(contentsOf: end)
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xedb8_8320 : value >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { table[Int(UInt8(truncatingIfNeeded: $0) ^ $1)] ^ $0 >> 8 }
    }
}

private extension Data {
    mutating func append16(_ value: UInt16) { append(UInt8(value & 0xff)); append(UInt8(value >> 8)) }
    mutating func append32(_ value: UInt32) {
        append16(UInt16(value & 0xffff))
        append16(UInt16(value >> 16))
    }
}
