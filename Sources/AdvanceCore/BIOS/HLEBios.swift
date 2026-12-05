import Foundation

/// High-level emulation of the GBA BIOS software interrupts, used when no BIOS dump is loaded.
/// The BIOS region holds a small hand-assembled IRQ dispatcher so games' interrupt handlers
/// run exactly as they would under the real BIOS.
final class HLEBios {
    unowned(unsafe) let bus: Bus
    unowned(unsafe) let irq: InterruptController
    unowned(unsafe) let scheduler: Scheduler
    /// True while an IntrWait is waiting (the SWI re-executes until its flags arrive).
    private var waiting = false
    /// The CPU, for running game code the sound driver calls back into.
    weak var cpu: CPU?
    /// Runs the CPU until it reaches the given address or executes the given number of
    /// instructions, handling events and interrupts as usual. Returns whether it got there.
    var runGuest: ((_ until: UInt32, _ budget: Int) -> Bool)?

    init(bus: Bus, irq: InterruptController, scheduler: Scheduler) {
        self.bus = bus
        self.irq = irq
        self.scheduler = scheduler
    }

    /// ARM code placed in the BIOS region. The IRQ vector saves registers, calls the
    /// handler pointer at 0x03007FFC, then returns from the interrupt.
    static func stubImage() -> [UInt8] {
        var words = [UInt32](repeating: 0, count: 0x4000 / 4)
        let returnFromException: UInt32 = 0xE1B0_F00E // movs pc, lr
        words[0x00 / 4] = 0xEA00_0000 &+ ((0x150 - 0x08) / 4)  // b 0x150 (reset)
        words[0x04 / 4] = returnFromException                   // undefined
        words[0x08 / 4] = returnFromException                   // swi (handled in HLE)
        words[0x0C / 4] = 0xE25E_F004                           // subs pc, lr, #4 (prefetch abort)
        words[0x10 / 4] = 0xE25E_F008                           // subs pc, lr, #8 (data abort)
        words[0x18 / 4] = 0xEA00_0042                           // b 0x128 (irq)
        words[0x1C / 4] = 0xE25E_F004                           // fiq
        // IRQ dispatcher at 0x128, matching the real BIOS entry point.
        words[0x128 / 4] = 0xE92D_500F  // stmfd sp!, {r0-r3, r12, lr}
        words[0x12C / 4] = 0xE3A0_0301  // mov r0, #0x04000000
        words[0x130 / 4] = 0xE28F_E000  // add lr, pc, #0
        words[0x134 / 4] = 0xE510_F004  // ldr pc, [r0, #-4]
        words[0x138 / 4] = 0xE8BD_500F  // ldmfd sp!, {r0-r3, r12, lr}
        words[0x13C / 4] = 0xE25E_F004  // subs pc, lr, #4
        // Opcodes the real BIOS has at these addresses; they show through BIOS open-bus reads.
        words[0x144 / 4] = 0xE55E_C002  // prefetched while returning from an IRQ
        words[0x190 / 4] = 0xE3A0_2004  // prefetched while returning from a SWI
        // Reset: jump to the cartridge.
        words[0x150 / 4] = 0xE3A0_E302  // mov lr, #0x08000000
        words[0x154 / 4] = 0xE12F_FF1E  // bx lr
        addSoundStubs(&words)
        return words.flatMap { w in (0..<4).map { UInt8(truncatingIfNeeded: w >> ($0 * 8)) } }
    }

    // MARK: - Memory helpers (untimed)

    func r8(_ a: UInt32) -> UInt8 { bus.load8(a) }
    func r16(_ a: UInt32) -> UInt16 { bus.load16(a & ~1) }
    func r32(_ a: UInt32) -> UInt32 { bus.load32(a & ~3) }
    func w8(_ a: UInt32, _ v: UInt8) { bus.store8(a, v) }
    func w16(_ a: UInt32, _ v: UInt16) { bus.store16(a & ~1, v) }
    func w32(_ a: UInt32, _ v: UInt32) { bus.store32(a & ~3, v) }

    // MARK: - Dispatch

    /// Runs SWI `number`. Returns true when handled (always, in HLE mode).
    func handle(_ number: Int, cpu: CPU) -> Bool {
        let r = cpu.r
        scheduler.advance(20)
        // The real SWI handler returns from 0x188, leaving its prefetch in the BIOS latch.
        bus.biosLatch = 0xE3A0_2004
        switch number {
        case 0x00: softReset(cpu)
        case 0x01: registerRamReset(r[0])
        case 0x02, 0x03:
            if !irq.pending { irq.halted = true }
        case 0x04: intrWait(cpu, discard: r[0] != 0, flags: UInt16(truncatingIfNeeded: r[1]))
        case 0x05:
            r[0] = 1; r[1] = 1
            intrWait(cpu, discard: true, flags: 1)
        case 0x06: divide(cpu, numerator: r[0], denominator: r[1])
        case 0x07: divide(cpu, numerator: r[1], denominator: r[0])
        case 0x08: r[0] = UInt32(UInt32(r[0]).squareRootFloor)
        case 0x09: r[0] = UInt32(bitPattern: Int32(HLEBios.arcTan(Int32(Int16(truncatingIfNeeded: r[0])))))
        case 0x0A:
            r[0] = UInt32(HLEBios.arcTan2(Int32(Int16(truncatingIfNeeded: r[0])), Int32(Int16(truncatingIfNeeded: r[1]))))
        case 0x0B: cpuSet(r[0], r[1], r[2])
        case 0x0C: cpuFastSet(r[0], r[1], r[2])
        case 0x0D: r[0] = 0xBAAE_187F
        case 0x0E: bgAffineSet(r[0], r[1], Int(r[2]))
        case 0x0F: objAffineSet(r[0], r[1], Int(r[2]), r[3])
        case 0x10: bitUnpack(r[0], r[1], r[2])
        case 0x11: write(lz77(r[0]), to: r[1], halfwords: false)
        case 0x12: write(lz77(r[0]), to: r[1], halfwords: true)
        case 0x13: huffman(r[0], r[1])
        case 0x14: write(runLength(r[0]), to: r[1], halfwords: false)
        case 0x15: write(runLength(r[0]), to: r[1], halfwords: true)
        case 0x16: write(diff8(r[0]), to: r[1], halfwords: false)
        case 0x17: write(diff8(r[0]), to: r[1], halfwords: true)
        case 0x18: write(diff16(r[0]), to: r[1], halfwords: true)
        case 0x19:
            let bias = bus.io16(0x88)
            bus.setIO16(0x88, (bias & ~0x3FE) | (r[0] != 0 ? 0x200 : 0))
        case 0x1F:
            let base = Double(r32(r[0] &+ 4))
            let exponent = (180.0 - Double(r[1]) - Double(r[2]) / 256.0) / 12.0
            r[0] = UInt32(clamping: Int64(base / pow(2.0, exponent)))
        case 0x27:
            // CustomHalt: r2 goes to HALTCNT.
            bus.store8(0x0400_0301, UInt8(truncatingIfNeeded: r[2]))
        default:
            // The sound driver; MultiBoot, HardReset and unknown numbers are ignored.
            _ = handleSound(number, cpu: cpu)
        }
        return true
    }

    // MARK: - System calls

    private func softReset(_ cpu: CPU) {
        let toRAM = r8(0x0300_7FFA) != 0
        for a in stride(from: UInt32(0x0300_7E00), to: 0x0300_8000, by: 4) { w32(a, 0) }
        setPostBootRegisters(cpu)
        cpu.jump(to: toRAM ? 0x0200_0000 : 0x0800_0000, thumb: false)
        cpu.flushed = true
    }

    /// Stack pointers and mode the BIOS leaves behind before entering the game.
    func setPostBootRegisters(_ cpu: CPU) {
        cpu.setCPSR(CPUMode.supervisor.rawValue)
        cpu.r[13] = 0x0300_7FE0; cpu.r[14] = 0
        cpu.spsr = 0
        cpu.setCPSR(CPUMode.irq.rawValue)
        cpu.r[13] = 0x0300_7FA0; cpu.r[14] = 0
        cpu.spsr = 0
        cpu.setCPSR(CPUMode.system.rawValue)
        for i in 0..<13 { cpu.r[i] = 0 }
        cpu.r[13] = 0x0300_7F00
        cpu.r[14] = 0
    }

    private func registerRamReset(_ flags: UInt32) {
        if flags & 0x01 != 0 { bus.ewram.initializeMemory(as: UInt8.self, repeating: 0, count: 0x40000) }
        if flags & 0x02 != 0 { bus.iwram.initializeMemory(as: UInt8.self, repeating: 0, count: 0x7E00) }
        if flags & 0x04 != 0 { bus.palette.initializeMemory(as: UInt8.self, repeating: 0, count: 0x400) }
        if flags & 0x08 != 0 { bus.vram.initializeMemory(as: UInt8.self, repeating: 0, count: 0x18000) }
        if flags & 0x10 != 0 { bus.oam.initializeMemory(as: UInt8.self, repeating: 0, count: 0x400) }
        if flags & 0x40 != 0 {
            for o in stride(from: 0x60, to: 0xA8, by: 2) { bus.ioWrite16(UInt32(0x0400_0000 + o), 0) }
        }
        if flags & 0x80 != 0 {
            for o in stride(from: 0x00, to: 0x60, by: 2) { bus.ioWrite16(UInt32(0x0400_0000 + o), 0) }
            bus.ioWrite16(0x0400_0000, 0x80)
            for o in [0x20, 0x26, 0x30, 0x36] { bus.ioWrite16(UInt32(0x0400_0000 + o), 0x100) }
        }
    }

    private func intrWait(_ cpu: CPU, discard: Bool, flags: UInt16) {
        irq.ime = true
        let biosIF: UInt32 = 0x0300_7FF8
        if !waiting {
            waiting = true
            if discard { w16(biosIF, r16(biosIF) & ~flags) }
        }
        let current = r16(biosIF)
        if current & flags != 0 {
            w16(biosIF, current & ~flags)
            waiting = false
            return
        }
        // Not yet: sleep, and run this SWI again after the interrupt handler returns.
        cpu.repeatCurrentInstruction()
        if !irq.pending { irq.halted = true }
    }

    private func divide(_ cpu: CPU, numerator: UInt32, denominator: UInt32) {
        let n = Int32(bitPattern: numerator), d = Int32(bitPattern: denominator)
        guard d != 0 else {
            // The real BIOS never returns sensibly here; mimic its typical result.
            cpu.r[0] = n < 0 ? UInt32.max : 1
            cpu.r[1] = numerator
            cpu.r[3] = 1
            return
        }
        if n == Int32.min && d == -1 {
            cpu.r[0] = UInt32(bitPattern: Int32.min); cpu.r[1] = 0; cpu.r[3] = UInt32(bitPattern: Int32.min)
            return
        }
        let q = n / d
        cpu.r[0] = UInt32(bitPattern: q)
        cpu.r[1] = UInt32(bitPattern: n % d)
        cpu.r[3] = UInt32(bitPattern: q < 0 ? -q : q)
        scheduler.advance(40)
    }

    static func arcTan(_ i: Int32) -> Int32 {
        let a = -((i &* i) >> 14)
        var b = ((0xA9 &* a) >> 14) &+ 0x390
        b = ((b &* a) >> 14) &+ 0x91C
        b = ((b &* a) >> 14) &+ 0xFB6
        b = ((b &* a) >> 14) &+ 0x16AA
        b = ((b &* a) >> 14) &+ 0x2081
        b = ((b &* a) >> 14) &+ 0x3651
        b = ((b &* a) >> 14) &+ 0xA2F9
        return (i &* b) >> 16
    }

    static func arcTan2(_ x: Int32, _ y: Int32) -> UInt16 {
        let result: Int32
        if y == 0 {
            result = x >= 0 ? 0 : 0x8000
        } else if x == 0 {
            result = y >= 0 ? 0x4000 : 0xC000
        } else if y >= 0 {
            if x >= 0 && x >= y {
                result = arcTan((y << 14) / x)
            } else if x < 0 && -x >= y {
                result = arcTan((y << 14) / x) + 0x8000
            } else {
                result = 0x4000 - arcTan((x << 14) / y)
            }
        } else {
            if x <= 0 && -x > -y {
                result = arcTan((y << 14) / x) + 0x8000
            } else if x > 0 && x >= -y {
                result = arcTan((y << 14) / x) + 0x10000
            } else {
                result = 0xC000 - arcTan((x << 14) / y)
            }
        }
        return UInt16(truncatingIfNeeded: result)
    }

    private func cpuSet(_ src: UInt32, _ dst: UInt32, _ control: UInt32) {
        let count = Int(control & 0x1F_FFFF)
        let fill = control & (1 << 24) != 0
        if control & (1 << 26) != 0 {
            var s = src & ~3, d = dst & ~3
            let value = r32(s)
            for _ in 0..<count {
                w32(d, fill ? value : r32(s))
                if !fill { s &+= 4 }
                d &+= 4
            }
            scheduler.advance(count * 2)
        } else {
            var s = src & ~1, d = dst & ~1
            let value = r16(s)
            for _ in 0..<count {
                w16(d, fill ? value : r16(s))
                if !fill { s &+= 2 }
                d &+= 2
            }
            scheduler.advance(count * 2)
        }
    }

    private func cpuFastSet(_ src: UInt32, _ dst: UInt32, _ control: UInt32) {
        let count = (Int(control & 0x1F_FFFF) + 7) & ~7
        let fill = control & (1 << 24) != 0
        var s = src & ~3, d = dst & ~3
        let value = r32(s)
        for _ in 0..<count {
            w32(d, fill ? value : r32(s))
            if !fill { s &+= 4 }
            d &+= 4
        }
        scheduler.advance(count)
    }

    private func bgAffineSet(_ src: UInt32, _ dst: UInt32, _ count: Int) {
        var s = src, d = dst
        for _ in 0..<count {
            let ox = Double(Int32(bitPattern: r32(s))) / 256
            let oy = Double(Int32(bitPattern: r32(s + 4))) / 256
            let cx = Double(Int16(bitPattern: r16(s + 8)))
            let cy = Double(Int16(bitPattern: r16(s + 10)))
            let sx = Double(Int16(bitPattern: r16(s + 12))) / 256
            let sy = Double(Int16(bitPattern: r16(s + 14))) / 256
            let theta = Double(r16(s + 16) >> 8) / 128 * .pi
            let a = cos(theta) * sx, b = -sin(theta) * sx
            let c = sin(theta) * sy, dd = cos(theta) * sy
            let rx = ox - (a * cx + b * cy)
            let ry = oy - (c * cx + dd * cy)
            w16(d, UInt16(truncatingIfNeeded: Int(a * 256)))
            w16(d + 2, UInt16(truncatingIfNeeded: Int(b * 256)))
            w16(d + 4, UInt16(truncatingIfNeeded: Int(c * 256)))
            w16(d + 6, UInt16(truncatingIfNeeded: Int(dd * 256)))
            w32(d + 8, UInt32(truncatingIfNeeded: Int(rx * 256)))
            w32(d + 12, UInt32(truncatingIfNeeded: Int(ry * 256)))
            s &+= 20
            d &+= 16
        }
    }

    private func objAffineSet(_ src: UInt32, _ dst: UInt32, _ count: Int, _ stride: UInt32) {
        var s = src, d = dst
        for _ in 0..<count {
            let sx = Double(Int16(bitPattern: r16(s))) / 256
            let sy = Double(Int16(bitPattern: r16(s + 2))) / 256
            let theta = Double(r16(s + 4) >> 8) / 128 * .pi
            let a = cos(theta) * sx, b = -sin(theta) * sx
            let c = sin(theta) * sy, dd = cos(theta) * sy
            w16(d, UInt16(truncatingIfNeeded: Int(a * 256)))
            w16(d &+ stride, UInt16(truncatingIfNeeded: Int(b * 256)))
            w16(d &+ stride * 2, UInt16(truncatingIfNeeded: Int(c * 256)))
            w16(d &+ stride * 3, UInt16(truncatingIfNeeded: Int(dd * 256)))
            s &+= 8
            d &+= stride * 4
        }
    }

    private func bitUnpack(_ src: UInt32, _ dst: UInt32, _ info: UInt32) {
        let length = Int(r16(info))
        let srcWidth = Int(r8(info + 2))
        let dstWidth = Int(r8(info + 3))
        let offsetWord = r32(info + 4)
        let dataOffset = offsetWord & 0x7FFF_FFFF
        let zeroFlag = offsetWord & 0x8000_0000 != 0
        guard [1, 2, 4, 8].contains(srcWidth), [1, 2, 4, 8, 16, 32].contains(dstWidth) else { return }

        var out: UInt32 = 0, outBits = 0
        var d = dst & ~3
        let mask = UInt32((1 << srcWidth) - 1)
        for i in 0..<length {
            let byte = UInt32(r8(src &+ UInt32(i)))
            for shift in stride(from: 0, to: 8, by: srcWidth) {
                var v = (byte >> UInt32(shift)) & mask
                if v != 0 || zeroFlag { v &+= dataOffset }
                out |= v << UInt32(outBits)
                outBits += dstWidth
                if outBits >= 32 {
                    w32(d, out); d &+= 4
                    out = 0; outBits = 0
                }
            }
        }
    }

    // MARK: - Decompression (into a buffer, then written out)

    private func write(_ data: [UInt8], to dst: UInt32, halfwords: Bool) {
        if halfwords {
            var d = dst & ~1
            var i = 0
            while i < data.count {
                let lo = UInt16(data[i]), hi = i + 1 < data.count ? UInt16(data[i + 1]) : 0
                w16(d, lo | hi << 8)
                d &+= 2; i += 2
            }
        } else {
            for (i, b) in data.enumerated() { w8(dst &+ UInt32(i), b) }
        }
        scheduler.advance(data.count)
    }

    private func lz77(_ src: UInt32) -> [UInt8] {
        let header = r32(src)
        let size = Int(header >> 8)
        var out = [UInt8]()
        out.reserveCapacity(size)
        var s = (src & ~3) + 4
        while out.count < size {
            let flags = r8(s); s &+= 1
            for bit in (0..<8).reversed() where out.count < size {
                if flags & (1 << bit) != 0 {
                    let b1 = Int(r8(s)), b2 = Int(r8(s + 1)); s &+= 2
                    let disp = ((b1 & 0xF) << 8 | b2) + 1
                    let length = (b1 >> 4) + 3
                    for _ in 0..<length where out.count < size {
                        let from = out.count - disp
                        out.append(from >= 0 ? out[from] : 0)
                    }
                } else {
                    out.append(r8(s)); s &+= 1
                }
            }
        }
        return out
    }

    private func runLength(_ src: UInt32) -> [UInt8] {
        let size = Int(r32(src) >> 8)
        var out = [UInt8]()
        out.reserveCapacity(size)
        var s = (src & ~3) + 4
        while out.count < size {
            let flag = Int(r8(s)); s &+= 1
            if flag & 0x80 != 0 {
                let value = r8(s); s &+= 1
                for _ in 0..<((flag & 0x7F) + 3) where out.count < size { out.append(value) }
            } else {
                for _ in 0..<((flag & 0x7F) + 1) where out.count < size { out.append(r8(s)); s &+= 1 }
            }
        }
        return out
    }

    private func diff8(_ src: UInt32) -> [UInt8] {
        let size = Int(r32(src) >> 8)
        var out = [UInt8](repeating: 0, count: size)
        var acc: UInt8 = 0
        for i in 0..<size {
            acc &+= r8(src &+ 4 &+ UInt32(i))
            out[i] = acc
        }
        return out
    }

    private func diff16(_ src: UInt32) -> [UInt8] {
        let size = Int(r32(src) >> 8) & ~1
        var out = [UInt8](repeating: 0, count: size)
        var acc: UInt16 = 0
        for i in stride(from: 0, to: size, by: 2) {
            acc &+= r16(src &+ 4 &+ UInt32(i))
            out[i] = UInt8(truncatingIfNeeded: acc)
            out[i + 1] = UInt8(truncatingIfNeeded: acc >> 8)
        }
        return out
    }

    private func huffman(_ source: UInt32, _ dest: UInt32) {
        var src = source & ~3
        var dst = dest
        let header = r32(src)
        var remaining = Int(header >> 8)
        var bits = Int(header & 0xF)
        if bits == 0 { bits = 8 }
        guard 32 % bits == 0 && bits != 1 else { return }
        let treeSize = Int(r8(src + 4)) * 2 + 1
        let treeBase = src + 5
        src = src + 5 + UInt32(treeSize)
        var nodePointer = treeBase
        var node = r8(nodePointer)
        var block: UInt32 = 0
        var bitsSeen = 0
        while remaining > 0 {
            var stream = r32(src)
            src &+= 4
            var left = 32
            while left > 0 && remaining > 0 {
                defer { left -= 1; stream <<= 1 }
                let next = (nodePointer & ~1) + UInt32(node & 0x3F) * 2 + 2
                let value: UInt8
                if stream & 0x8000_0000 != 0 {
                    if node & 0x40 != 0 { value = r8(next + 1) } else {
                        nodePointer = next + 1; node = r8(nodePointer); continue
                    }
                } else {
                    if node & 0x80 != 0 { value = r8(next) } else {
                        nodePointer = next; node = r8(nodePointer); continue
                    }
                }
                block |= (UInt32(value) & UInt32((1 << bits) - 1)) << UInt32(bitsSeen)
                bitsSeen += bits
                nodePointer = treeBase
                node = r8(nodePointer)
                if bitsSeen == 32 {
                    w32(dst, block); dst &+= 4
                    remaining -= 4
                    bitsSeen = 0; block = 0
                }
            }
        }
    }

    // MARK: - Save state

    func save(_ w: StateWriter) { w.write(waiting) }
    func load(_ r: StateReader) throws { waiting = try r.readBool() }
}

extension UInt32 {
    /// Integer square root, rounded down.
    var squareRootFloor: UInt32 {
        var x = UInt32(Double(self).squareRoot())
        while UInt64(x) * UInt64(x) > UInt64(self) { x -= 1 }
        while UInt64(x + 1) * UInt64(x + 1) <= UInt64(self) { x += 1 }
        return x
    }
}
