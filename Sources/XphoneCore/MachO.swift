import Foundation

/// Reads just enough of a Mach-O file to reject anything that isn't an iPhone app executable.
enum MachO {
    static func checkIOSExecutable(_ data: Data) throws {
        let bytes = [UInt8](data.prefix(1 << 16))
        func word(_ offset: Int) throws -> UInt32 {
            guard offset >= 0, offset + 4 <= bytes.count else { throw BuildError.notAnIOSExecutable("it is cut short") }
            return (0..<4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
        }
        guard try word(0) == 0xfeed_facf else { throw BuildError.notAnIOSExecutable("it is not a 64-bit Mach-O file") }
        guard try word(4) == 0x0100_000c else { throw BuildError.notAnIOSExecutable("it is not arm64") }
        guard try word(12) == 2 else { throw BuildError.notAnIOSExecutable("it is not an executable") }

        var offset = 32
        for _ in 0..<(try word(16)) {
            let command = try word(offset), size = Int(try word(offset + 4))
            if command == 0x32 {  // LC_BUILD_VERSION
                guard try word(offset + 8) == 2 else { throw BuildError.notAnIOSExecutable("it is not for iOS") }
                return
            }
            guard size >= 8 else { throw BuildError.notAnIOSExecutable("it is damaged") }
            offset += size
        }
        throw BuildError.notAnIOSExecutable("it does not name a platform")
    }
}
