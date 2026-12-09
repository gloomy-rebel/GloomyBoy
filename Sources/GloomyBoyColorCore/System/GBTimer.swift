import GloomyBoyCore

/// DIV, TIMA, TMA and TAC. DIV is the top byte of a 16-bit counter that runs at the CPU clock;
/// TIMA counts falling edges of one of that counter's bits.
final class GBTimer {
    unowned(unsafe) var bus: GBBus!
    private var counter: UInt32 = 0
    private var tima: UInt8 = 0
    private var tma: UInt8 = 0
    private var tac: UInt8 = 0

    func reset(color: Bool) {
        counter = color ? 0x1EA0 : 0xABCC
        tima = 0; tma = 0; tac = 0
    }

    /// The counter bit TIMA watches for each TAC setting (4096, 262144, 65536 and 16384 Hz).
    private var watchedBit: UInt32 { [9, 3, 5, 7][Int(tac & 3)] }
    private var enabled: Bool { tac & 4 != 0 }

    func advance(_ cycles: Int) {
        let old = counter
        counter = (counter &+ UInt32(cycles)) & 0xFFFF
        guard enabled else { return }
        // A falling edge of bit n is a step of the counter above it.
        let shift = watchedBit + 1
        let edges = ((old &+ UInt32(cycles)) >> shift) - (old >> shift)
        for _ in 0..<edges { increment() }
    }

    private func increment() {
        if tima == 0xFF {
            tima = tma
            bus.request(0x04)
        } else {
            tima &+= 1
        }
    }

    func resetDivider() {
        if enabled && counter & (1 << watchedBit) != 0 { increment() }
        counter = 0
    }

    func read(_ address: UInt16) -> UInt8 {
        switch address {
        case 0xFF04: return UInt8(counter >> 8)
        case 0xFF05: return tima
        case 0xFF06: return tma
        default: return tac | 0xF8
        }
    }

    func write(_ address: UInt16, _ value: UInt8) {
        switch address {
        case 0xFF04: resetDivider()
        case 0xFF05: tima = value
        case 0xFF06: tma = value
        default:
            // Changing the setting can itself produce a falling edge.
            let wasHigh = enabled && counter & (1 << watchedBit) != 0
            tac = value & 7
            if wasHigh && !(enabled && counter & (1 << watchedBit) != 0) { increment() }
        }
    }

    func save(_ w: StateWriter) { w.write(counter); w.write(tima); w.write(tma); w.write(tac) }
    func restore(_ r: StateReader) throws {
        counter = try r.read(); tima = try r.read(); tma = try r.read(); tac = try r.read()
    }
}

/// The buttons, laid out like the GBA keypad's first eight bits.
public struct GBButtons: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let a      = GBButtons(rawValue: 1 << 0)
    public static let b      = GBButtons(rawValue: 1 << 1)
    public static let select = GBButtons(rawValue: 1 << 2)
    public static let start  = GBButtons(rawValue: 1 << 3)
    public static let right  = GBButtons(rawValue: 1 << 4)
    public static let left   = GBButtons(rawValue: 1 << 5)
    public static let up     = GBButtons(rawValue: 1 << 6)
    public static let down   = GBButtons(rawValue: 1 << 7)
}

/// The P1 register: the buttons are read as two groups of four, chosen by bits 4 and 5.
final class GBJoypad {
    unowned(unsafe) var bus: GBBus!
    private(set) var pressed: GBButtons = []
    private var select: UInt8 = 0x30

    func reset() { pressed = []; select = 0x30 }

    /// Pressed buttons as active-low bits 0-3 for the selected groups.
    private var lines: UInt8 {
        var low: UInt8 = 0
        if select & 0x10 == 0 { low |= pressed.rawValue >> 4 }
        if select & 0x20 == 0 { low |= pressed.rawValue & 0x0F }
        return ~low & 0x0F
    }

    func read() -> UInt8 { 0xC0 | select | lines }

    func write(_ value: UInt8) {
        let before = lines
        select = value & 0x30
        if before & ~lines != 0 { bus.request(0x10) }
    }

    func set(_ buttons: GBButtons) {
        var b = buttons
        // A real D-pad cannot press opposite directions.
        if b.contains([.left, .right]) { b.remove([.left, .right]) }
        if b.contains([.up, .down]) { b.remove([.up, .down]) }
        let before = lines
        pressed = b
        if before & ~lines != 0 { bus.request(0x10) }
    }

    func save(_ w: StateWriter) { w.write(pressed.rawValue); w.write(select) }
    func restore(_ r: StateReader) throws {
        pressed = GBButtons(rawValue: try r.read()); select = try r.read()
    }
}

/// The serial port. There is no link cable, but a game can still start a transfer; the bytes it
/// sends are collected so test ROMs can report their results.
final class GBSerial {
    unowned(unsafe) var bus: GBBus!
    private var data: UInt8 = 0
    private var control: UInt8 = 0
    private var countdown = 0
    /// Everything the game has sent.
    var output: [UInt8] = []

    func reset() { data = 0; control = 0; countdown = 0 }

    func read(_ address: UInt16) -> UInt8 {
        address == 0xFF01 ? data : control | (bus.isColor ? 0x7C : 0x7E)
    }

    func write(_ address: UInt16, _ value: UInt8) {
        if address == 0xFF01 { data = value; return }
        control = value & 0x83
        // With the internal clock a byte takes 8 bits at 8192 Hz.
        if value & 0x81 == 0x81 { countdown = 4096 }
    }

    func advance(_ cycles: Int) {
        guard countdown > 0 else { return }
        countdown -= cycles
        if countdown <= 0 {
            countdown = 0
            output.append(data)
            data = 0xFF // nothing is connected
            control &= 0x7F
            bus.request(0x08)
        }
    }

    func save(_ w: StateWriter) { w.write(data); w.write(control); w.write(Int32(countdown)) }
    func restore(_ r: StateReader) throws { data = try r.read(); control = try r.read(); countdown = Int(try r.read() as Int32) }
}
