/// The four DMA channels.
final class DMAController {
    enum Timing: UInt16 { case immediate = 0, vblank = 1, hblank = 2, special = 3 }

    unowned(unsafe) let bus: Bus
    unowned(unsafe) let irq: InterruptController
    unowned(unsafe) let scheduler: Scheduler

    private var sourceReg = [UInt32](repeating: 0, count: 4)
    private var destReg = [UInt32](repeating: 0, count: 4)
    private var countReg = [UInt16](repeating: 0, count: 4)
    private var control = [UInt16](repeating: 0, count: 4)
    private var source = [UInt32](repeating: 0, count: 4)
    private var dest = [UInt32](repeating: 0, count: 4)
    private var count = [UInt32](repeating: 0, count: 4)
    /// Last value a DMA read, returned for reads it cannot make (e.g. BIOS).
    private var latch: UInt32 = 0

    private static let irqs: [Interrupt] = [.dma0, .dma1, .dma2, .dma3]

    init(bus: Bus, irq: InterruptController, scheduler: Scheduler) {
        self.bus = bus
        self.irq = irq
        self.scheduler = scheduler
    }

    func read16(_ o: Int) -> UInt16 {
        let rel = o - 0xB0
        let i = rel / 12
        return rel % 12 == 10 ? control[i] : 0
    }

    func write16(_ o: Int, _ v: UInt16) {
        let rel = o - 0xB0
        let i = rel / 12
        bus.setIO16(o, v)
        switch rel % 12 {
        case 0: sourceReg[i] = (sourceReg[i] & 0xFFFF_0000) | UInt32(v)
        case 2: sourceReg[i] = (sourceReg[i] & 0xFFFF) | UInt32(v) << 16
        case 4: destReg[i] = (destReg[i] & 0xFFFF_0000) | UInt32(v)
        case 6: destReg[i] = (destReg[i] & 0xFFFF) | UInt32(v) << 16
        case 8: countReg[i] = v
        default: setControl(i, v)
        }
    }

    private func setControl(_ i: Int, _ v: UInt16) {
        let wasEnabled = control[i] & 0x8000 != 0
        control[i] = v & (i == 3 ? 0xFFE0 : 0xF7E0)
        let enabled = v & 0x8000 != 0
        guard enabled && !wasEnabled else { return }
        source[i] = sourceReg[i] & (i == 0 ? 0x07FF_FFFF : 0x0FFF_FFFF)
        dest[i] = destReg[i] & (i == 3 ? 0x0FFF_FFFF : 0x07FF_FFFF)
        count[i] = UInt32(countReg[i])
        if timing(i) == .immediate { transfer(i) }
    }

    @inline(__always) private func timing(_ i: Int) -> Timing { Timing(rawValue: (control[i] >> 12) & 3)! }
    @inline(__always) private func enabled(_ i: Int) -> Bool { control[i] & 0x8000 != 0 }

    func trigger(_ t: Timing) {
        for i in 0..<4 where enabled(i) && timing(i) == t { transfer(i) }
    }

    /// Sound FIFO `fifo` (0 = A, 1 = B) is running low.
    func fifoRequest(_ fifo: Int) {
        let address: UInt32 = 0x0400_00A0 + UInt32(fifo) * 4
        for i in 1...2 where enabled(i) && timing(i) == .special && destReg[i] & 0x0FFF_FFFF == address {
            transfer(i)
        }
    }

    private func transfer(_ i: Int) {
        let ctrl = control[i]
        let fifoMode = (i == 1 || i == 2) && timing(i) == .special
        var units = fifoMode ? 4 : Int(count[i] & (i == 3 ? 0xFFFF : 0x3FFF))
        if units == 0 { units = i == 3 ? 0x10000 : 0x4000 }
        let word = fifoMode || ctrl & 0x400 != 0
        let size: UInt32 = word ? 4 : 2
        let srcControl = (ctrl >> 7) & 3
        let dstControl = fifoMode ? 2 : (ctrl >> 5) & 3
        let srcStep: UInt32 = srcControl == 1 ? 0 &- size : (srcControl == 2 ? 0 : size)
        let dstStep: UInt32 = dstControl == 1 ? 0 &- size : (dstControl == 2 ? 0 : size)

        var src = source[i]
        var dst = dest[i]

        // EEPROM size detection: reads send 9/17-bit requests, writes 73/81 bits.
        if i == 3, let e = bus.cart.eeprom, dst >> 24 == 0x0D, e.addressBits == 0 {
            if units == 9 || units == 73 { e.addressBits = 6 } else if units == 17 || units == 81 { e.addressBits = 14 }
        }

        var cycles = 2
        var seq = false
        for _ in 0..<units {
            if word {
                if src >= 0x0200_0000 { latch = bus.load32(src & ~3) }
                bus.store32(dst & ~3, latch)
            } else {
                if src >= 0x0200_0000 {
                    let h = UInt32(bus.load16(src & ~1))
                    latch = h | h << 16
                }
                bus.store16(dst & ~1, UInt16(truncatingIfNeeded: latch >> ((dst & 2) * 8)))
            }
            cycles += bus.accessCost(src, word: word, seq: seq) + bus.accessCost(dst, word: word, seq: seq)
            seq = true
            src &+= srcStep
            dst &+= dstStep
        }
        scheduler.advance(cycles)

        source[i] = src
        dest[i] = dst
        if ctrl & 0x4000 != 0 { irq.request(DMAController.irqs[i]) }

        if ctrl & 0x200 != 0 && timing(i) != .immediate {
            count[i] = UInt32(countReg[i])
            if dstControl == 3 { dest[i] = destReg[i] & (i == 3 ? 0x0FFF_FFFF : 0x07FF_FFFF) }
        } else {
            control[i] &= 0x7FFF
            bus.setIO16(0xBA + i * 12, control[i])
        }
    }

    func reset() {
        for i in 0..<4 {
            sourceReg[i] = 0; destReg[i] = 0; countReg[i] = 0; control[i] = 0
            source[i] = 0; dest[i] = 0; count[i] = 0
        }
        latch = 0
    }

    func save(_ w: StateWriter) {
        for i in 0..<4 {
            w.write(sourceReg[i]); w.write(destReg[i]); w.write(countReg[i]); w.write(control[i])
            w.write(source[i]); w.write(dest[i]); w.write(count[i])
        }
        w.write(latch)
    }

    func load(_ r: StateReader) throws {
        for i in 0..<4 {
            sourceReg[i] = try r.read(); destReg[i] = try r.read(); countReg[i] = try r.read(); control[i] = try r.read()
            source[i] = try r.read(); dest[i] = try r.read(); count[i] = try r.read()
        }
        latch = try r.read()
    }
}
