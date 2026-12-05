import Foundation

public enum BIOSError: Error, CustomStringConvertible {
    case wrongSize(Int)

    public var description: String {
        switch self {
        case .wrongSize(let n): return "A GBA BIOS is exactly 16384 bytes; this file is \(n) bytes."
        }
    }
}

/// Loading and checking a user-supplied BIOS dump.
public enum BIOSImage {
    public static let size = 0x4000
    /// CRC32 of the retail GBA BIOS.
    public static let retailCRC: UInt32 = 0x8197_7335

    public static func load(url: URL) throws -> [UInt8] {
        let data = [UInt8](try Data(contentsOf: url))
        try validate(data)
        return data
    }

    public static func validate(_ data: [UInt8]) throws {
        guard data.count == size else { throw BIOSError.wrongSize(data.count) }
    }

    /// True for the retail BIOS; other images (e.g. the DS version) may still work.
    public static func isRetail(_ data: [UInt8]) -> Bool { CRC32.checksum(data) == retailCRC }
}
