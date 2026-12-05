/// Kind of save memory on the cartridge.
public enum BackupType: String, Sendable {
    case none, sram, flash64, flash128, eeprom

    public var byteCount: Int {
        switch self {
        case .none: return 0
        case .sram: return 0x8000
        case .flash64: return 0x10000
        case .flash128: return 0x20000
        case .eeprom: return 0x2000
        }
    }
}

/// Battery-backed save memory. Contents are the raw `.sav` bytes.
public class BackupMemory {
    public internal(set) var bytes: [UInt8]
    /// Set on every write; the frontend clears it after flushing to disk.
    public var dirty = false

    init(size: Int) { bytes = Array(repeating: 0xFF, count: size) }

    func read8(_ addr: UInt32) -> UInt8 { 0xFF }
    func write8(_ addr: UInt32, _ value: UInt8) {}

    /// Loads saved contents. Shorter data (e.g. a 512-byte EEPROM file) fills the start.
    public func load(_ data: [UInt8]) {
        let n = min(data.count, bytes.count)
        bytes.replaceSubrange(0..<n, with: data[0..<n])
        dirty = false
    }

    /// The bytes to write to disk; EEPROM trims to its detected size.
    public var saveData: [UInt8] { bytes }

    func saveState(_ w: StateWriter) { w.write(array: bytes) }
    func loadState(_ r: StateReader) throws {
        let b = try r.readArray()
        if b.count == bytes.count { bytes = b }
    }
}

/// 32 KB battery-backed SRAM on an 8-bit bus.
final class SRAM: BackupMemory {
    init() { super.init(size: BackupType.sram.byteCount) }

    override func read8(_ addr: UInt32) -> UInt8 { bytes[Int(addr & 0x7FFF)] }

    override func write8(_ addr: UInt32, _ value: UInt8) {
        let i = Int(addr & 0x7FFF)
        if bytes[i] != value { bytes[i] = value; dirty = true }
    }
}

/// 64 KB or 128 KB flash with the standard AA/55 command protocol.
final class Flash: BackupMemory {
    private let large: Bool
    private var state = 0
    private var idMode = false
    private var eraseArmed = false
    private var writeArmed = false
    private var bankArmed = false
    private var bank = 0

    init(large: Bool) {
        self.large = large
        super.init(size: large ? BackupType.flash128.byteCount : BackupType.flash64.byteCount)
    }

    // Sanyo LE26FV10N1TS (128 KB) and Panasonic MN63F805MNP (64 KB) IDs.
    private var manufacturer: UInt8 { large ? 0x62 : 0x32 }
    private var device: UInt8 { large ? 0x13 : 0x1B }

    override func read8(_ addr: UInt32) -> UInt8 {
        let a = Int(addr & 0xFFFF)
        if idMode && a < 2 { return a == 0 ? manufacturer : device }
        return bytes[bank * 0x10000 + a]
    }

    override func write8(_ addr: UInt32, _ value: UInt8) {
        let a = Int(addr & 0xFFFF)
        if writeArmed {
            writeArmed = false
            bytes[bank * 0x10000 + a] = value
            dirty = true
            return
        }
        if bankArmed && a == 0 {
            bankArmed = false
            bank = Int(value & 1)
            return
        }
        switch state {
        case 0:
            if a == 0x5555 && value == 0xAA { state = 1 } else if value == 0xF0 { idMode = false }
        case 1:
            state = (a == 0x2AAA && value == 0x55) ? 2 : 0
        default:
            state = 0
            if eraseArmed {
                eraseArmed = false
                if a == 0x5555 && value == 0x10 {
                    for i in 0..<bytes.count { bytes[i] = 0xFF }
                    dirty = true
                } else if value == 0x30 {
                    let base = bank * 0x10000 + (a & 0xF000)
                    for i in base..<base + 0x1000 { bytes[i] = 0xFF }
                    dirty = true
                }
            } else if a == 0x5555 {
                switch value {
                case 0x90: idMode = true
                case 0xF0: idMode = false
                case 0x80: eraseArmed = true
                case 0xA0: writeArmed = true
                case 0xB0: bankArmed = large
                default: break
                }
            }
        }
    }

    override func saveState(_ w: StateWriter) {
        super.saveState(w)
        w.write(Int32(state)); w.write(idMode); w.write(eraseArmed); w.write(writeArmed)
        w.write(bankArmed); w.write(Int32(bank))
    }

    override func loadState(_ r: StateReader) throws {
        try super.loadState(r)
        state = Int(try r.read() as Int32); idMode = try r.readBool(); eraseArmed = try r.readBool()
        writeArmed = try r.readBool(); bankArmed = try r.readBool(); bank = Int(try r.read() as Int32)
    }
}

/// Serial EEPROM (512 B with 6-bit addresses, or 8 KB with 14-bit addresses), accessed one bit at a time.
final class EEPROM: BackupMemory {
    private enum State: Int32 { case idle, readAddress, readStop, reading, writeAddress, writeData, writeStop }

    /// 0 until the size is known: 6 for 512 B, 14 for 8 KB.
    var addressBits = 0
    private var state = State.idle
    private var command = 0
    private var count = 0
    private var address = 0
    private var buffer: UInt64 = 0
    private var readBitsLeft = 0

    init() { super.init(size: BackupType.eeprom.byteCount) }

    override var saveData: [UInt8] { addressBits == 6 ? Array(bytes[0..<512]) : bytes }

    override func load(_ data: [UInt8]) {
        super.load(data)
        if data.count == 512 { addressBits = 6 } else if data.count == 0x2000 { addressBits = 14 }
    }

    private var blockMask: Int { addressBits == 6 ? 0x3F : 0x3FF }

    func writeBit(_ value: UInt16) {
        let bit = Int(value & 1)
        if addressBits == 0 { addressBits = 14 }
        switch state {
        case .idle, .reading:
            if state == .reading { state = .idle; count = 0; command = 0 }
            command = (command << 1) | bit
            count += 1
            if count == 2 {
                state = command == 0b11 ? .readAddress : (command == 0b10 ? .writeAddress : .idle)
                count = 0; command = 0; address = 0
            }
        case .readAddress:
            address = (address << 1) | bit
            count += 1
            if count == addressBits { state = .readStop }
        case .readStop:
            address &= blockMask
            readBitsLeft = 68
            state = .reading
        case .writeAddress:
            address = (address << 1) | bit
            count += 1
            if count == addressBits { state = .writeData; count = 0; buffer = 0 }
        case .writeData:
            buffer = (buffer << 1) | UInt64(bit)
            count += 1
            if count == 64 { state = .writeStop }
        case .writeStop:
            let base = (address & blockMask) * 8
            for i in 0..<8 { bytes[base + i] = UInt8(truncatingIfNeeded: buffer >> UInt64(56 - i * 8)) }
            dirty = true
            state = .idle; count = 0; command = 0
        }
    }

    func readBit() -> UInt16 {
        guard state == .reading else { return 1 }
        readBitsLeft -= 1
        if readBitsLeft >= 64 { return 0 }
        let index = 63 - readBitsLeft
        let byte = bytes[address * 8 + index / 8]
        if readBitsLeft == 0 { state = .idle; count = 0; command = 0 }
        return UInt16((byte >> UInt8(7 - index % 8)) & 1)
    }

    override func saveState(_ w: StateWriter) {
        super.saveState(w)
        w.write(Int32(addressBits)); w.write(state.rawValue); w.write(Int32(command)); w.write(Int32(count))
        w.write(Int32(address)); w.write(buffer); w.write(Int32(readBitsLeft))
    }

    override func loadState(_ r: StateReader) throws {
        try super.loadState(r)
        addressBits = Int(try r.read() as Int32)
        state = State(rawValue: try r.read()) ?? .idle
        command = Int(try r.read() as Int32); count = Int(try r.read() as Int32)
        address = Int(try r.read() as Int32); buffer = try r.read(); readBitsLeft = Int(try r.read() as Int32)
    }
}
