import Foundation

public enum CartridgeError: Error, CustomStringConvertible {
    case empty
    case tooLarge(Int)

    public var description: String {
        switch self {
        case .empty: return "The ROM file is empty."
        case .tooLarge(let n): return "The ROM is \(n) bytes; the GBA addresses at most 32 MB."
        }
    }
}

/// A loaded Game Pak: ROM image plus its save memory.
public final class Cartridge {
    public static let maxROMSize = 0x0200_0000

    /// 32 MB buffer; bytes past the real ROM hold the open-bus pattern so reads never need a bounds check.
    let rom: UnsafeMutablePointer<UInt8>
    public let romSize: Int
    public let title: String
    public let gameCode: String
    public let backupType: BackupType
    public let backup: BackupMemory?
    let eeprom: EEPROM?
    /// GPIO port with a real-time clock, for games that have one.
    public let gpio: GPIO?
    /// CRC32 of the ROM, used to match save states to games.
    public let checksum: UInt32

    public convenience init(url: URL) throws {
        try self.init(data: [UInt8](try Data(contentsOf: url)))
    }

    public init(data: [UInt8], backupOverride: BackupType? = nil) throws {
        guard !data.isEmpty else { throw CartridgeError.empty }
        guard data.count <= Cartridge.maxROMSize else { throw CartridgeError.tooLarge(data.count) }
        romSize = data.count
        let rom = UnsafeMutablePointer<UInt8>.allocate(capacity: Cartridge.maxROMSize)
        self.rom = rom
        data.withUnsafeBufferPointer { rom.update(from: $0.baseAddress!, count: data.count) }
        // Unused ROM space reads back the low address bits (halfword address / 2).
        var i = (data.count + 1) & ~1
        if data.count & 1 == 1 { rom[data.count] = UInt8(truncatingIfNeeded: (data.count >> 1) >> 8) }
        while i < Cartridge.maxROMSize {
            let v = (i >> 1) & 0xFFFF
            rom[i] = UInt8(truncatingIfNeeded: v)
            rom[i + 1] = UInt8(truncatingIfNeeded: v >> 8)
            i += 2
        }

        title = Cartridge.ascii(data, 0xA0, 12)
        gameCode = Cartridge.ascii(data, 0xAC, 4)
        checksum = CRC32.checksum(data)

        let type = backupOverride ?? Cartridge.detectBackup(data)
        backupType = type
        switch type {
        case .none: backup = nil; eeprom = nil
        case .sram: backup = SRAM(); eeprom = nil
        case .flash64: backup = Flash(large: false); eeprom = nil
        case .flash128: backup = Flash(large: true); eeprom = nil
        case .eeprom:
            let e = EEPROM()
            backup = e; eeprom = e
        }
        gpio = Cartridge.contains(data, "SIIRTC_V") ? GPIO(rom: rom, rtc: RTC()) : nil
    }

    static func contains(_ data: [UInt8], _ marker: String) -> Bool {
        let needle = Array(marker.utf8)
        return data.withUnsafeBytes { hay in
            needle.withUnsafeBytes { n in
                memmem(hay.baseAddress, hay.count, n.baseAddress, n.count) != nil
            }
        }
    }

    deinit { rom.deallocate() }

    /// Original halfwords under cheat ROM patches, by offset.
    private var patchedHalfwords: [Int: UInt16] = [:]

    /// Replaces the halfword at a ROM address (cheat ROM patches); undone by `restoreROMPatches`.
    func patchROM16(_ address: UInt32, _ value: UInt16) {
        let offset = Int(address & 0x01FF_FFFE)
        if patchedHalfwords[offset] == nil {
            patchedHalfwords[offset] = UInt16(rom[offset]) | UInt16(rom[offset + 1]) << 8
        }
        rom[offset] = UInt8(truncatingIfNeeded: value)
        rom[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    func restoreROMPatches() {
        for (offset, original) in patchedHalfwords {
            rom[offset] = UInt8(truncatingIfNeeded: original)
            rom[offset + 1] = UInt8(truncatingIfNeeded: original >> 8)
        }
        patchedHalfwords.removeAll()
    }

    /// Whether `addr` (0x0Dxxxxxx) maps to the EEPROM rather than ROM.
    @inline(__always)
    func isEEPROM(_ addr: UInt32) -> Bool {
        eeprom != nil && (romSize <= 0x0100_0000 || addr & 0x00FF_FF00 == 0x00FF_FF00)
    }

    private static func ascii(_ data: [UInt8], _ offset: Int, _ count: Int) -> String {
        guard data.count >= offset + count else { return "" }
        let bytes = data[offset..<offset + count].prefix { $0 != 0 }
        // Homebrew often has no header; only accept printable ASCII.
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return "" }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Finds the save library ID string Nintendo's SDK embeds in every ROM.
    static func detectBackup(_ data: [UInt8]) -> BackupType {
        let markers: [(String, BackupType)] = [
            ("EEPROM_V", .eeprom), ("SRAM_V", .sram), ("SRAM_F_V", .sram),
            ("FLASH_V", .flash64), ("FLASH512_V", .flash64), ("FLASH1M_V", .flash128),
        ]
        let patterns = markers.map { (Array($0.0.utf8), $0.1) }
        return data.withUnsafeBufferPointer { buf -> BackupType in
            var i = 0
            let n = buf.count
            while i + 12 <= n {
                let c = buf[i]
                if c == 0x45 || c == 0x53 || c == 0x46 { // E, S, F
                    for (p, t) in patterns where i + p.count <= n {
                        var match = true
                        for j in 0..<p.count where buf[i + j] != p[j] { match = false; break }
                        if match { return t }
                    }
                }
                i += 4
            }
            return .sram
        }
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return ~crc
    }
}
