import Foundation
import GloomyBoyCore

public enum GBCartridgeError: Error, CustomStringConvertible {
    case tooSmall
    case tooLarge(Int)
    case unsupported(UInt8)

    public var description: String {
        switch self {
        case .tooSmall: return "The file is too small to be a Game Boy ROM."
        case .tooLarge(let n): return "The ROM is \(n) bytes; Game Boy cartridges hold at most 8 MB."
        case .unsupported(let type): return "This cartridge type (0x\(String(type, radix: 16, uppercase: true))) is not supported."
        }
    }
}

/// The cartridge hardware that maps ROM and RAM into the CPU's address space.
enum Mapper {
    case none, mbc1, mbc2, mbc3, mbc5
}

/// A loaded Game Boy or Game Boy Color cartridge: ROM image, save RAM and the mapper chip.
public final class GBCartridge {
    public static let maxROMSize = 8 << 20

    let rom: [UInt8]
    let mapper: Mapper
    public let title: String
    /// Header byte 0x143: bit 7 set means the game has Color features.
    public let cgbFlag: UInt8
    public let cartridgeType: UInt8
    /// True for games that run only on the Color hardware.
    public var colorOnly: Bool { cgbFlag == 0xC0 }
    /// True when the game has Color features, so the console runs in Color mode.
    public var supportsColor: Bool { cgbFlag & 0x80 != 0 }
    public let hasBattery: Bool
    public var romSize: Int { rom.count }
    public let hasClock: Bool
    /// Cartridge RAM. Persisted by the app when `hasBattery` is set and `ramDirty` becomes true.
    public private(set) var ram: [UInt8]
    public var ramDirty = false
    /// The MBC3 real-time clock, when the cartridge has one.
    public let clock: GBClock?
    /// CRC32 of the ROM, to match save states to games.
    public let checksum: UInt32

    // Mapper registers
    private var ramEnabled = false
    private var romBank = 1
    private var ramBank = 0
    private var mode = 0 // MBC1 banking mode
    private var latch: UInt8 = 0xFF
    private let romBankMask: Int
    private let ramBankCount: Int

    public convenience init(url: URL) throws {
        try self.init(data: [UInt8](try Data(contentsOf: url)))
    }

    public init(data: [UInt8]) throws {
        guard data.count >= 0x150 else { throw GBCartridgeError.tooSmall }
        guard data.count <= GBCartridge.maxROMSize else { throw GBCartridgeError.tooLarge(data.count) }

        let type = data[0x147]
        let battery: Bool, timer: Bool
        switch type {
        case 0x00, 0x08, 0x09: mapper = .none; battery = type == 0x09; timer = false
        case 0x01, 0x02, 0x03: mapper = .mbc1; battery = type == 0x03; timer = false
        case 0x05, 0x06: mapper = .mbc2; battery = type == 0x06; timer = false
        case 0x0F, 0x10: mapper = .mbc3; battery = true; timer = true
        case 0x11, 0x12, 0x13: mapper = .mbc3; battery = type == 0x13; timer = false
        case 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E: mapper = .mbc5; battery = type == 0x1B || type == 0x1E; timer = false
        default: throw GBCartridgeError.unsupported(type)
        }
        cartridgeType = type
        hasBattery = battery
        hasClock = timer

        // The ROM is padded to the size the header declares, so bank reads never go out of range.
        let declared = 0x8000 << Int(min(data[0x148], 8))
        var image = data
        if image.count < declared { image += [UInt8](repeating: 0xFF, count: declared - image.count) }
        rom = image
        romBankMask = max(1, image.count / 0x4000) - 1

        let ramSizes = [0, 0x800, 0x2000, 0x8000, 0x20000, 0x10000]
        var ramSize = Int(data[0x149]) < ramSizes.count ? ramSizes[Int(data[0x149])] : 0
        if mapper == .mbc2 { ramSize = 512 }
        ram = [UInt8](repeating: mapper == .mbc2 ? 0xFF : 0, count: ramSize)
        ramBankCount = max(1, ramSize / 0x2000)
        clock = timer ? GBClock() : nil

        cgbFlag = data[0x143]
        let titleEnd = cgbFlag & 0x80 != 0 ? 0x13F : 0x144
        let bytes = data[0x134..<titleEnd].prefix { $0 != 0 }.filter { $0 >= 0x20 && $0 < 0x7F }
        title = String(decoding: bytes, as: UTF8.self)
        checksum = GBCartridge.crc32(image)
    }

    /// Loads save RAM from a `.sav` file's bytes; a file of the wrong size is padded or cut.
    public func loadRAM(_ data: [UInt8]) {
        for i in 0..<ram.count { ram[i] = i < data.count ? data[i] : ram[i] }
        if mapper == .mbc2 { for i in 0..<ram.count { ram[i] |= 0xF0 } }
    }

    // MARK: - CPU access

    @inline(__always)
    func readROM(_ address: Int) -> UInt8 {
        if address < 0x4000 {
            if mapper == .mbc1 && mode == 1 {
                return rom[(((ramBank << 5) & romBankMask) << 14) | address]
            }
            return rom[address]
        }
        return rom[((effectiveROMBank & romBankMask) << 14) | (address & 0x3FFF)]
    }

    private var effectiveROMBank: Int {
        switch mapper {
        case .none: return 1
        case .mbc1:
            var bank = romBank & 0x1F
            if bank == 0 { bank = 1 }
            return bank | (ramBank << 5)
        case .mbc2, .mbc3: return romBank == 0 ? 1 : romBank
        case .mbc5: return romBank
        }
    }

    func readRAM(_ address: Int) -> UInt8 {
        switch mapper {
        case .none:
            return ram.isEmpty ? 0xFF : ram[address & (ram.count - 1)]
        case .mbc2:
            return ramEnabled ? ram[address & 0x1FF] : 0xFF
        case .mbc3 where ramBank >= 0x08:
            return ramEnabled ? (clock?.read(register: ramBank) ?? 0xFF) : 0xFF
        default:
            guard ramEnabled, !ram.isEmpty else { return 0xFF }
            return ram[ramOffset(address)]
        }
    }

    func writeRAM(_ address: Int, _ value: UInt8) {
        switch mapper {
        case .none:
            if !ram.isEmpty { ram[address & (ram.count - 1)] = value; ramDirty = true }
        case .mbc2:
            guard ramEnabled else { return }
            ram[address & 0x1FF] = value | 0xF0
            ramDirty = true
        case .mbc3 where ramBank >= 0x08:
            if ramEnabled { clock?.write(register: ramBank, value) }
        default:
            guard ramEnabled, !ram.isEmpty else { return }
            let offset = ramOffset(address)
            if ram[offset] != value { ram[offset] = value; ramDirty = true }
        }
    }

    private func ramOffset(_ address: Int) -> Int {
        var bank = ramBank
        if mapper == .mbc1 { bank = mode == 1 ? ramBank : 0 }
        return ((bank % ramBankCount) << 13) | (address & 0x1FFF)
    }

    /// Writes to 0x0000-0x7FFF: mapper registers.
    func writeControl(_ address: Int, _ value: UInt8) {
        switch mapper {
        case .none: break
        case .mbc1:
            switch address >> 13 {
            case 0: ramEnabled = value & 0x0F == 0x0A
            case 1: romBank = Int(value & 0x1F)
            case 2: ramBank = Int(value & 0x03)
            default: mode = Int(value & 1)
            }
        case .mbc2:
            if address < 0x4000 {
                if address & 0x100 == 0 { ramEnabled = value & 0x0F == 0x0A } else { romBank = Int(value & 0x0F) }
            }
        case .mbc3:
            switch address >> 13 {
            case 0: ramEnabled = value & 0x0F == 0x0A
            case 1: romBank = Int(value & 0x7F)
            case 2: ramBank = Int(value)
            default:
                if latch == 0 && value == 1 { clock?.latch() }
                latch = value
            }
        case .mbc5:
            switch address >> 12 {
            case 0, 1: ramEnabled = value == 0x0A
            case 2: romBank = (romBank & 0x100) | Int(value)
            case 3: romBank = (romBank & 0xFF) | (Int(value & 1) << 8)
            case 4, 5: ramBank = Int(value & 0x0F)
            default: break
            }
        }
    }

    // MARK: - Save states

    func save(_ w: StateWriter) {
        w.write(array: ram)
        w.write(ramEnabled); w.write(Int32(romBank)); w.write(Int32(ramBank)); w.write(Int32(mode)); w.write(latch)
        w.write(clock != nil)
        clock?.save(w)
    }

    func restore(_ r: StateReader) throws {
        let saved = try r.readArray()
        guard saved.count == ram.count else { throw SaveStateError.wrongGame }
        ram = saved
        ramEnabled = try r.readBool()
        romBank = Int(try r.read() as Int32)
        ramBank = Int(try r.read() as Int32)
        mode = Int(try r.read() as Int32)
        latch = try r.read()
        if try r.readBool() { try clock?.restore(r) }
        ramDirty = true
    }

    static func crc32(_ data: [UInt8]) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return ~crc
    }
}

/// The MBC3 real-time clock. Time is counted from the host clock, so the game's clock keeps
/// running while the emulator is closed, like a cartridge with a battery.
public final class GBClock {
    /// The host's current time; replaced in tests.
    public var now: () -> Date = { Date() }
    /// The time at which the clock read zero.
    private var start: Date
    private var halted = false
    private var frozen: Int64 = 0
    private var carry = false
    private var latched = [UInt8](repeating: 0, count: 5)

    init() { start = Date() }

    private var elapsed: Int64 { halted ? frozen : max(0, Int64(now().timeIntervalSince(start))) }

    /// Seconds, minutes, hours, day low, day high (bit 0 = day bit 8, bit 6 = halt, bit 7 = carry).
    private var registers: [UInt8] {
        let total = elapsed
        let days = total / 86400
        let overflow = carry || days >= 512
        let day = Int(days % 512)
        return [UInt8(total % 60), UInt8(total / 60 % 60), UInt8(total / 3600 % 24), UInt8(day & 0xFF),
                UInt8(day >> 8) | (halted ? 0x40 : 0) | (overflow ? 0x80 : 0)]
    }

    func latch() { latched = registers }

    func read(register: Int) -> UInt8 {
        let index = register - 0x08
        return index >= 0 && index < 5 ? latched[index] : 0xFF
    }

    func write(register: Int, _ value: UInt8) {
        var regs = registers
        switch register {
        case 0x08: regs[0] = value % 60
        case 0x09: regs[1] = value % 60
        case 0x0A: regs[2] = value % 24
        case 0x0B: regs[3] = value
        case 0x0C:
            regs[4] = value & 0xC1
            carry = value & 0x80 != 0
        default: return
        }
        let day = Int64(regs[3]) | Int64(regs[4] & 1) << 8
        let total = day * 86400 + Int64(regs[2]) * 3600 + Int64(regs[1]) * 60 + Int64(regs[0])
        let willHalt = regs[4] & 0x40 != 0
        if willHalt { frozen = total } else { start = now().addingTimeInterval(-Double(total)) }
        halted = willHalt
        changed = true
    }

    /// True after the game changed the clock; the app writes `persistentData` then.
    public internal(set) var changed = false

    /// What the app stores next to the save: when the clock read zero, plus its halt state.
    public var persistentData: [UInt8] {
        var out: [UInt8] = []
        withUnsafeBytes(of: Int64(start.timeIntervalSince1970).bigEndian) { out += $0 }
        out.append(halted ? 1 : 0)
        withUnsafeBytes(of: frozen.bigEndian) { out += $0 }
        out.append(carry ? 1 : 0)
        return out
    }

    public func loadPersistentData(_ data: [UInt8]) {
        guard data.count == 18 else { return }
        func int64(_ range: Range<Int>) -> Int64 { data[range].reduce(0) { $0 << 8 | Int64($1) } }
        start = Date(timeIntervalSince1970: Double(int64(0..<8)))
        halted = data[8] != 0
        frozen = int64(9..<17)
        carry = data[17] != 0
    }

    func save(_ w: StateWriter) {
        w.write(array: persistentData)
        w.write(array: latched)
    }

    func restore(_ r: StateReader) throws {
        loadPersistentData(try r.readArray())
        let l = try r.readArray()
        if l.count == 5 { latched = l }
    }
}
