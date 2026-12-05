import Foundation

/// The cartridge GPIO port: four pins mapped into ROM space at 0x080000C4 (data), 0x080000C6
/// (direction, 1 = output from the GBA) and 0x080000C8 (1 = registers readable). Games with a
/// real-time clock wire a Seiko S-3511 to it.
///
/// While the port is readable its registers replace six ROM bytes. Instead of checking every ROM
/// read, the port patches those bytes in the ROM buffer whenever its state changes.
public final class GPIO {
    public static let dataOffset = 0xC4
    private let rom: UnsafeMutablePointer<UInt8>
    private let originalBytes: [UInt8]

    private(set) var data: UInt8 = 0
    private(set) var direction: UInt8 = 0
    private(set) var readable = false
    public let rtc: RTC

    init(rom: UnsafeMutablePointer<UInt8>, rtc: RTC) {
        self.rom = rom
        self.rtc = rtc
        originalBytes = (0..<6).map { rom[GPIO.dataOffset + $0] }
    }

    /// Whether `addr` (a ROM-region address) is one of the port's registers.
    @inline(__always)
    static func isRegister(_ addr: UInt32) -> Bool {
        let o = addr & 0x01FF_FFFF
        return o >= 0xC4 && o < 0xCA
    }

    func write(_ addr: UInt32, _ value: UInt16) {
        switch addr & 0x01FF_FFFE {
        case 0xC4:
            // Only output pins take the written value; input pins keep what the device drives.
            data = (data & ~direction) | (UInt8(truncatingIfNeeded: value) & direction & 0xF)
            rtc.pinsChanged(data)
            if direction & 2 == 0 { data = (data & ~2) | (rtc.sio ? 2 : 0) }
        case 0xC6:
            direction = UInt8(truncatingIfNeeded: value) & 0xF
        case 0xC8:
            readable = value & 1 != 0
        default:
            break
        }
        refreshROM()
    }

    /// Byte writes reach the port as the low byte of a halfword; the high byte is unused.
    func write8(_ addr: UInt32, _ value: UInt8) {
        guard addr & 1 == 0 else { return }
        write(addr, UInt16(value))
    }

    private func refreshROM() {
        if readable {
            let values = [data, 0, direction, 0, readable ? 1 : 0, 0]
            for (i, v) in values.enumerated() { rom[GPIO.dataOffset + i] = v }
        } else {
            for (i, v) in originalBytes.enumerated() { rom[GPIO.dataOffset + i] = v }
        }
    }

    // MARK: Save state

    func save(_ w: StateWriter) {
        w.write(data); w.write(direction); w.write(readable)
        rtc.save(w)
    }

    func load(_ r: StateReader) throws {
        data = try r.read(); direction = try r.read(); readable = try r.readBool()
        try rtc.load(r)
        refreshROM()
    }
}

/// Seiko S-3511 real-time clock, driven bit-serially over the GPIO pins
/// (SCK = pin 0, SIO = pin 1, CS = pin 2).
///
/// A transfer starts when CS goes high. The first byte is the command `0110 ccc r`
/// (r = 1 reads); the chip latches SIO on each rising edge of SCK, and when reading it drives
/// the next bit on SIO at that edge. Data bytes travel least-significant bit first.
public final class RTC {
    /// Status register bits.
    public static let powerFailFlag: UInt8 = 0x80
    public static let mode24h: UInt8 = 0x40

    /// The time source. Replace it for deterministic runs.
    public var clock: () -> Date = Date.init
    /// Seconds added to `clock()`; set when a game writes the date and time.
    public var offset: TimeInterval = 0
    public private(set) var status: UInt8 = RTC.mode24h

    private enum Phase: UInt8 { case idle, command, writing, reading }
    private var phase = Phase.idle
    private var command: UInt8 = 0
    private var shift: UInt8 = 0
    private var bitCount = 0
    private var buffer: [UInt8] = []
    private var byteIndex = 0
    private var lastSCK = false
    private var lastCS = false
    /// The level the chip drives on SIO while reading.
    private(set) var sio = false

    public init() {}

    // MARK: Pins

    func pinsChanged(_ pins: UInt8) {
        let sck = pins & 1 != 0, inBit = pins & 2 != 0, cs = pins & 4 != 0
        defer { lastSCK = sck; lastCS = cs }

        guard cs else {
            phase = .idle
            return
        }
        if !lastCS {
            phase = .command; shift = 0; bitCount = 0
        }
        guard sck && !lastSCK else { return } // act on rising edges only

        switch phase {
        case .idle:
            break
        case .command, .writing:
            if inBit { shift |= 1 << UInt8(bitCount) }
            bitCount += 1
            if bitCount == 8 {
                let byte = shift
                shift = 0; bitCount = 0
                if phase == .command { begin(command: byte) } else { received(byte) }
            }
        case .reading:
            guard byteIndex < buffer.count else { sio = true; return }
            sio = buffer[byteIndex] >> UInt8(bitCount) & 1 != 0
            bitCount += 1
            if bitCount == 8 { bitCount = 0; byteIndex += 1 }
        }
    }

    private func begin(command raw: UInt8) {
        // Games send the command most-significant bit first; accept either order.
        var c = raw
        if c >> 4 != 6 { c = RTC.reverseBits(raw) }
        guard c >> 4 == 6 else { phase = .idle; return }
        command = (c >> 1) & 7
        let reading = c & 1 != 0
        byteIndex = 0
        switch command {
        case 0: // reset
            status = 0
            offset = RTC.epoch2000.timeIntervalSince(clock())
            phase = .idle
        case 1: // status register
            if reading { buffer = [status]; phase = .reading } else { buffer = [0]; phase = .writing }
        case 2: // date and time
            if reading { buffer = dateTimeBytes(); phase = .reading } else { buffer = [UInt8](repeating: 0, count: 7); phase = .writing }
        case 3: // time only
            if reading { buffer = Array(dateTimeBytes()[4...]); phase = .reading } else { buffer = [UInt8](repeating: 0, count: 3); phase = .writing }
        case 4: // alarm / interrupt settings: accepted and ignored
            if reading { buffer = [0, 0]; phase = .reading } else { buffer = [0, 0]; phase = .writing }
        default:
            phase = .idle
        }
        bitCount = 0
    }

    private func received(_ byte: UInt8) {
        guard byteIndex < buffer.count else { return }
        buffer[byteIndex] = byte
        byteIndex += 1
        guard byteIndex == buffer.count else { return }
        switch command {
        case 1: status = byte & 0x6A
        case 2: setDateTime(buffer)
        case 3: setTime(buffer)
        default: break
        }
        phase = .idle
    }

    // MARK: Time

    private static let epoch2000: Date = {
        var c = DateComponents()
        c.year = 2000; c.month = 1; c.day = 1
        return Calendar.current.date(from: c) ?? Date(timeIntervalSince1970: 946_684_800)
    }()

    var now: Date { clock().addingTimeInterval(offset) }

    /// Year (00-99), month, day, weekday (0 = Sunday), hour, minute, second, all BCD.
    func dateTimeBytes() -> [UInt8] {
        let c = Calendar.current.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: now)
        let hour = c.hour ?? 0
        var hourByte: UInt8
        if status & RTC.mode24h != 0 {
            hourByte = RTC.bcd(hour)
        } else {
            hourByte = RTC.bcd(hour % 12)
        }
        if hour >= 12 { hourByte |= 0x80 } // PM flag
        return [RTC.bcd((c.year ?? 2000) % 100), RTC.bcd(c.month ?? 1), RTC.bcd(c.day ?? 1),
                UInt8(((c.weekday ?? 1) - 1) & 7), hourByte, RTC.bcd(c.minute ?? 0), RTC.bcd(c.second ?? 0)]
    }

    private func setDateTime(_ b: [UInt8]) {
        var c = DateComponents()
        c.year = 2000 + RTC.binary(b[0]); c.month = RTC.binary(b[1]); c.day = RTC.binary(b[2])
        c.hour = hour(from: b[4]); c.minute = RTC.binary(b[5]); c.second = RTC.binary(b[6])
        if let date = Calendar.current.date(from: c) { offset = date.timeIntervalSince(clock()) }
    }

    private func setTime(_ b: [UInt8]) {
        let current = Calendar.current.dateComponents([.year, .month, .day], from: now)
        var c = current
        c.hour = hour(from: b[0]); c.minute = RTC.binary(b[1]); c.second = RTC.binary(b[2])
        if let date = Calendar.current.date(from: c) { offset = date.timeIntervalSince(clock()) }
    }

    private func hour(from byte: UInt8) -> Int {
        let h = RTC.binary(byte & 0x3F)
        if status & RTC.mode24h != 0 { return h }
        return byte & 0x80 != 0 ? h % 12 + 12 : h % 12
    }

    static func bcd(_ v: Int) -> UInt8 { UInt8((v / 10) << 4 | v % 10) }
    static func binary(_ v: UInt8) -> Int { Int(v >> 4) * 10 + Int(v & 0xF) }
    static func reverseBits(_ v: UInt8) -> UInt8 {
        var r: UInt8 = 0
        for i in 0..<8 where v & (1 << i) != 0 { r |= 0x80 >> i }
        return r
    }

    // MARK: Persistence (kept beside the save file)

    /// Status register and clock offset, for storing next to the game's save.
    public var persistentData: [UInt8] {
        let w = StateWriter()
        w.write(UInt32(0x4352_5453)) // "STRC"
        w.write(status)
        w.write(offset.bitPattern)
        return w.data
    }

    public func loadPersistentData(_ data: [UInt8]) {
        let r = StateReader(data)
        guard (try? r.read() as UInt32) == 0x4352_5453,
              let s: UInt8 = try? r.read(), let bits: UInt64 = try? r.read() else { return }
        status = s
        offset = Double(bitPattern: bits)
    }

    // MARK: Save state

    func save(_ w: StateWriter) {
        w.write(status); w.write(offset.bitPattern)
        w.write(phase.rawValue); w.write(command); w.write(shift); w.write(Int32(bitCount))
        w.write(array: buffer); w.write(Int32(byteIndex))
        w.write(lastSCK); w.write(lastCS); w.write(sio)
    }

    func load(_ r: StateReader) throws {
        status = try r.read(); offset = Double(bitPattern: try r.read())
        phase = Phase(rawValue: try r.read()) ?? .idle
        command = try r.read(); shift = try r.read(); bitCount = Int(try r.read() as Int32)
        buffer = try r.readArray(); byteIndex = Int(try r.read() as Int32)
        lastSCK = try r.readBool(); lastCS = try r.readBool(); sio = try r.readBool()
    }
}
