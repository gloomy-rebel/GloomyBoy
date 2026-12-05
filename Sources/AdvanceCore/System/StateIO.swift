public enum SaveStateError: Error, CustomStringConvertible {
    case truncated
    case badMagic
    case unsupportedVersion(UInt32)
    case wrongGame

    public var description: String {
        switch self {
        case .truncated: return "The save state is incomplete."
        case .badMagic: return "The file is not a SwiftAdvance save state."
        case .unsupportedVersion(let v): return "Save state version \(v) is not supported."
        case .wrongGame: return "The save state belongs to a different game."
        }
    }
}

/// Little-endian binary writer used by save states.
public final class StateWriter {
    public private(set) var data: [UInt8] = []

    public init() { data.reserveCapacity(512 * 1024) }

    public func write<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    public func write(_ value: Bool) { data.append(value ? 1 : 0) }

    public func write(bytes pointer: UnsafeRawPointer, count: Int) {
        data.append(contentsOf: UnsafeRawBufferPointer(start: pointer, count: count))
    }

    /// Length-prefixed byte array.
    public func write(array: [UInt8]) {
        write(UInt32(array.count))
        data.append(contentsOf: array)
    }
}

/// Reader matching `StateWriter`.
public final class StateReader {
    private let data: [UInt8]
    private var offset = 0

    public init(_ data: [UInt8]) { self.data = data }

    public func read<T: FixedWidthInteger>() throws -> T {
        let size = MemoryLayout<T>.size
        guard offset + size <= data.count else { throw SaveStateError.truncated }
        var value: T = 0
        withUnsafeMutableBytes(of: &value) { dst in
            data.withUnsafeBytes { src in
                dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[offset..<offset + size]))
            }
        }
        offset += size
        return T(littleEndian: value)
    }

    public func readBool() throws -> Bool { (try read() as UInt8) != 0 }

    public func read(into pointer: UnsafeMutableRawPointer, count: Int) throws {
        guard offset + count <= data.count else { throw SaveStateError.truncated }
        data.withUnsafeBytes { src in
            pointer.copyMemory(from: src.baseAddress! + offset, byteCount: count)
        }
        offset += count
    }

    public func readArray() throws -> [UInt8] {
        let count = Int(try read() as UInt32)
        guard offset + count <= data.count else { throw SaveStateError.truncated }
        defer { offset += count }
        return Array(data[offset..<offset + count])
    }
}
