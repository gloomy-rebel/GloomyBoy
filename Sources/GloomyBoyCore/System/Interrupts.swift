/// Interrupt sources, as bit positions in IE/IF.
public enum Interrupt: UInt16 {
    case vblank = 0x0001
    case hblank = 0x0002
    case vcounter = 0x0004
    case timer0 = 0x0008
    case timer1 = 0x0010
    case timer2 = 0x0020
    case timer3 = 0x0040
    case serial = 0x0080
    case dma0 = 0x0100
    case dma1 = 0x0200
    case dma2 = 0x0400
    case dma3 = 0x0800
    case keypad = 0x1000
    case gamepak = 0x2000
}

/// IE / IF / IME and the halt state.
public final class InterruptController {
    var ie: UInt16 = 0 { didSet { update() } }
    var iflags: UInt16 = 0 { didSet { update() } }
    var ime: Bool = false { didSet { update() } }
    var halted = false

    /// True when an enabled interrupt is pending and IME is set (CPSR.I still applies).
    private(set) var irqLine = false
    /// True when any enabled interrupt is pending, which wakes the CPU from halt regardless of IME.
    private(set) var pending = false

    @inline(__always)
    func request(_ irq: Interrupt) { iflags |= irq.rawValue }

    func acknowledge(_ mask: UInt16) { iflags &= ~mask }

    private func update() {
        pending = (ie & iflags & 0x3FFF) != 0
        irqLine = ime && pending
        if pending { halted = false }
    }

    func reset() {
        ie = 0; iflags = 0; ime = false; halted = false
    }

    func save(_ w: StateWriter) {
        w.write(ie); w.write(iflags); w.write(ime); w.write(halted)
    }

    func load(_ r: StateReader) throws {
        ie = try r.read(); iflags = try r.read(); ime = try r.readBool(); halted = try r.readBool()
    }
}
