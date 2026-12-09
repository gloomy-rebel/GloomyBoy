import GloomyBoyCore

/// The Game Boy's CPU, a Sharp SM83 (a Z80-like core). `step()` runs one instruction, or one
/// idle period while halted, and returns how many CPU clock cycles it took.
final class SM83 {
    unowned(unsafe) let bus: GBBus

    var a: UInt8 = 0, f: UInt8 = 0
    var b: UInt8 = 0, c: UInt8 = 0
    var d: UInt8 = 0, e: UInt8 = 0
    var h: UInt8 = 0, l: UInt8 = 0
    var sp: UInt16 = 0, pc: UInt16 = 0
    var ime = false
    var halted = false
    /// Set by HALT with interrupts off and one pending: the next byte is read twice.
    private var haltBug = false
    /// EI takes effect after the instruction that follows it.
    private var eiCountdown = 0

    static let flagZ: UInt8 = 0x80, flagN: UInt8 = 0x40, flagH: UInt8 = 0x20, flagC: UInt8 = 0x10

    init(bus: GBBus) { self.bus = bus }

    /// Registers as left by the boot ROM.
    func reset(color: Bool) {
        if color {
            a = 0x11; f = 0x80; b = 0x00; c = 0x00; d = 0xFF; e = 0x56; h = 0x00; l = 0x0D
        } else {
            a = 0x01; f = 0xB0; b = 0x00; c = 0x13; d = 0x00; e = 0xD8; h = 0x01; l = 0x4D
        }
        sp = 0xFFFE; pc = 0x0100
        ime = false; halted = false; haltBug = false; eiCountdown = 0
    }

    var af: UInt16 {
        get { UInt16(a) << 8 | UInt16(f) }
        set { a = UInt8(newValue >> 8); f = UInt8(newValue & 0xF0) }
    }
    var bc: UInt16 {
        get { UInt16(b) << 8 | UInt16(c) }
        set { b = UInt8(newValue >> 8); c = UInt8(newValue & 0xFF) }
    }
    var de: UInt16 {
        get { UInt16(d) << 8 | UInt16(e) }
        set { d = UInt8(newValue >> 8); e = UInt8(newValue & 0xFF) }
    }
    var hl: UInt16 {
        get { UInt16(h) << 8 | UInt16(l) }
        set { h = UInt8(newValue >> 8); l = UInt8(newValue & 0xFF) }
    }

    // MARK: - Memory helpers

    @inline(__always) private func read(_ address: UInt16) -> UInt8 { bus.read(address) }
    @inline(__always) private func write(_ address: UInt16, _ value: UInt8) { bus.write(address, value) }

    @inline(__always) private func fetch() -> UInt8 {
        let value = bus.read(pc)
        if haltBug { haltBug = false } else { pc &+= 1 }
        return value
    }

    @inline(__always) private func fetch16() -> UInt16 {
        let low = UInt16(fetch())
        return low | UInt16(fetch()) << 8
    }

    @inline(__always) private func push(_ value: UInt16) {
        sp &-= 1; write(sp, UInt8(value >> 8))
        sp &-= 1; write(sp, UInt8(value & 0xFF))
    }

    @inline(__always) private func pop() -> UInt16 {
        let low = UInt16(read(sp)); sp &+= 1
        let high = UInt16(read(sp)); sp &+= 1
        return high << 8 | low
    }

    @inline(__always) private func getR(_ i: Int) -> UInt8 {
        switch i {
        case 0: return b
        case 1: return c
        case 2: return d
        case 3: return e
        case 4: return h
        case 5: return l
        case 6: return read(hl)
        default: return a
        }
    }

    @inline(__always) private func setR(_ i: Int, _ v: UInt8) {
        switch i {
        case 0: b = v
        case 1: c = v
        case 2: d = v
        case 3: e = v
        case 4: h = v
        case 5: l = v
        case 6: write(hl, v)
        default: a = v
        }
    }

    @inline(__always) private func getRP(_ i: Int) -> UInt16 {
        switch i {
        case 0: return bc
        case 1: return de
        case 2: return hl
        default: return sp
        }
    }

    @inline(__always) private func setRP(_ i: Int, _ v: UInt16) {
        switch i {
        case 0: bc = v
        case 1: de = v
        case 2: hl = v
        default: sp = v
        }
    }

    @inline(__always) private func condition(_ i: Int) -> Bool {
        switch i {
        case 0: return f & SM83.flagZ == 0
        case 1: return f & SM83.flagZ != 0
        case 2: return f & SM83.flagC == 0
        default: return f & SM83.flagC != 0
        }
    }

    // MARK: - ALU

    private func alu(_ op: Int, _ v: UInt8) {
        switch op {
        case 0: // ADD
            let r = UInt16(a) + UInt16(v)
            f = (UInt8(truncatingIfNeeded: r) == 0 ? SM83.flagZ : 0)
                | ((a & 0xF) + (v & 0xF) > 0xF ? SM83.flagH : 0) | (r > 0xFF ? SM83.flagC : 0)
            a = UInt8(truncatingIfNeeded: r)
        case 1: // ADC
            let carry: UInt16 = f & SM83.flagC != 0 ? 1 : 0
            let r = UInt16(a) + UInt16(v) + carry
            f = (UInt8(truncatingIfNeeded: r) == 0 ? SM83.flagZ : 0)
                | (UInt16(a & 0xF) + UInt16(v & 0xF) + carry > 0xF ? SM83.flagH : 0) | (r > 0xFF ? SM83.flagC : 0)
            a = UInt8(truncatingIfNeeded: r)
        case 2, 7: // SUB, CP
            let r = Int(a) - Int(v)
            let result = UInt8(truncatingIfNeeded: r)
            f = SM83.flagN | (result == 0 ? SM83.flagZ : 0)
                | ((a & 0xF) < (v & 0xF) ? SM83.flagH : 0) | (r < 0 ? SM83.flagC : 0)
            if op == 2 { a = result }
        case 3: // SBC
            let carry = f & SM83.flagC != 0 ? 1 : 0
            let r = Int(a) - Int(v) - carry
            let result = UInt8(truncatingIfNeeded: r)
            f = SM83.flagN | (result == 0 ? SM83.flagZ : 0)
                | (Int(a & 0xF) - Int(v & 0xF) - carry < 0 ? SM83.flagH : 0) | (r < 0 ? SM83.flagC : 0)
            a = result
        case 4: // AND
            a &= v
            f = (a == 0 ? SM83.flagZ : 0) | SM83.flagH
        case 5: // XOR
            a ^= v
            f = a == 0 ? SM83.flagZ : 0
        default: // OR
            a |= v
            f = a == 0 ? SM83.flagZ : 0
        }
    }

    private func inc8(_ v: UInt8) -> UInt8 {
        let r = v &+ 1
        f = (f & SM83.flagC) | (r == 0 ? SM83.flagZ : 0) | (v & 0xF == 0xF ? SM83.flagH : 0)
        return r
    }

    private func dec8(_ v: UInt8) -> UInt8 {
        let r = v &- 1
        f = (f & SM83.flagC) | SM83.flagN | (r == 0 ? SM83.flagZ : 0) | (v & 0xF == 0 ? SM83.flagH : 0)
        return r
    }

    private func addHL(_ v: UInt16) {
        let r = UInt32(hl) + UInt32(v)
        f = (f & SM83.flagZ) | ((hl & 0xFFF) + (v & 0xFFF) > 0xFFF ? SM83.flagH : 0) | (r > 0xFFFF ? SM83.flagC : 0)
        hl = UInt16(truncatingIfNeeded: r)
    }

    /// SP plus a signed byte; the flags come from the low byte's addition.
    private func spPlus(_ offset: UInt8) -> UInt16 {
        let r = sp &+ UInt16(bitPattern: Int16(Int8(bitPattern: offset)))
        f = ((sp & 0xF) + UInt16(offset & 0xF) > 0xF ? SM83.flagH : 0) | ((sp & 0xFF) + UInt16(offset) > 0xFF ? SM83.flagC : 0)
        return r
    }

    private func daa() {
        var adjust: UInt8 = 0
        var carry = f & SM83.flagC != 0
        if f & SM83.flagN == 0 {
            if f & SM83.flagH != 0 || a & 0x0F > 9 { adjust |= 0x06 }
            if carry || a > 0x99 { adjust |= 0x60; carry = true }
            a = a &+ adjust
        } else {
            if f & SM83.flagH != 0 { adjust |= 0x06 }
            if carry { adjust |= 0x60 }
            a = a &- adjust
        }
        f = (f & SM83.flagN) | (a == 0 ? SM83.flagZ : 0) | (carry ? SM83.flagC : 0)
    }

    // MARK: - Stepping

    func step() -> Int {
        let pending = bus.interruptEnable & bus.interruptFlag & 0x1F
        if halted {
            guard pending != 0 else { return 4 }
            halted = false
        }
        if ime && pending != 0 {
            let bit = pending.trailingZeroBitCount
            ime = false
            bus.interruptFlag &= ~(1 << UInt8(bit))
            push(pc)
            pc = 0x40 + UInt16(bit) * 8
            return 20
        }
        let cycles = execute(fetch()) * 4
        if eiCountdown > 0 {
            eiCountdown -= 1
            if eiCountdown == 0 { ime = true }
        }
        return cycles
    }

    /// Runs one opcode and returns its length in machine cycles (4 clock cycles each).
    private func execute(_ op: UInt8) -> Int {
        switch op {
        case 0x00: return 1
        case 0x10: // STOP
            _ = fetch()
            bus.stop()
            return 1
        case 0x76: // HALT
            if !ime && bus.interruptEnable & bus.interruptFlag & 0x1F != 0 { haltBug = true } else { halted = true }
            return 1

        case 0x01, 0x11, 0x21, 0x31: setRP(Int(op >> 4), fetch16()); return 3
        case 0x02: write(bc, a); return 2
        case 0x12: write(de, a); return 2
        case 0x22: write(hl, a); hl &+= 1; return 2
        case 0x32: write(hl, a); hl &-= 1; return 2
        case 0x0A: a = read(bc); return 2
        case 0x1A: a = read(de); return 2
        case 0x2A: a = read(hl); hl &+= 1; return 2
        case 0x3A: a = read(hl); hl &-= 1; return 2
        case 0x03, 0x13, 0x23, 0x33: let i = Int(op >> 4); setRP(i, getRP(i) &+ 1); return 2
        case 0x0B, 0x1B, 0x2B, 0x3B: let i = Int(op >> 4); setRP(i, getRP(i) &- 1); return 2
        case 0x09, 0x19, 0x29, 0x39: addHL(getRP(Int(op >> 4))); return 2

        case 0x04, 0x0C, 0x14, 0x1C, 0x24, 0x2C, 0x34, 0x3C:
            let i = Int(op >> 3)
            setR(i, inc8(getR(i)))
            return i == 6 ? 3 : 1
        case 0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D:
            let i = Int(op >> 3)
            setR(i, dec8(getR(i)))
            return i == 6 ? 3 : 1
        case 0x06, 0x0E, 0x16, 0x1E, 0x26, 0x2E, 0x36, 0x3E:
            let i = Int(op >> 3)
            setR(i, fetch())
            return i == 6 ? 3 : 2

        case 0x07: // RLCA
            let carry = a >> 7
            a = a << 1 | carry
            f = carry != 0 ? SM83.flagC : 0
            return 1
        case 0x0F: // RRCA
            let carry = a & 1
            a = a >> 1 | carry << 7
            f = carry != 0 ? SM83.flagC : 0
            return 1
        case 0x17: // RLA
            let carry = a >> 7
            a = a << 1 | (f & SM83.flagC != 0 ? 1 : 0)
            f = carry != 0 ? SM83.flagC : 0
            return 1
        case 0x1F: // RRA
            let carry = a & 1
            a = a >> 1 | (f & SM83.flagC != 0 ? 0x80 : 0)
            f = carry != 0 ? SM83.flagC : 0
            return 1
        case 0x27: daa(); return 1
        case 0x2F: a = ~a; f |= SM83.flagN | SM83.flagH; return 1
        case 0x37: f = (f & SM83.flagZ) | SM83.flagC; return 1
        case 0x3F: f = (f & SM83.flagZ) | (f & SM83.flagC != 0 ? 0 : SM83.flagC); return 1

        case 0x08: // LD (a16),SP
            let address = fetch16()
            write(address, UInt8(sp & 0xFF))
            write(address &+ 1, UInt8(sp >> 8))
            return 5

        case 0x18: // JR
            let offset = Int8(bitPattern: fetch())
            pc = pc &+ UInt16(bitPattern: Int16(offset))
            return 3
        case 0x20, 0x28, 0x30, 0x38:
            let offset = Int8(bitPattern: fetch())
            if condition(Int(op >> 3) & 3) {
                pc = pc &+ UInt16(bitPattern: Int16(offset))
                return 3
            }
            return 2

        case 0x40...0x7F: // LD r,r'
            let dst = Int(op >> 3) & 7, src = Int(op) & 7
            setR(dst, getR(src))
            return dst == 6 || src == 6 ? 2 : 1
        case 0x80...0xBF:
            let src = Int(op) & 7
            alu(Int(op >> 3) & 7, getR(src))
            return src == 6 ? 2 : 1

        case 0xC0, 0xC8, 0xD0, 0xD8:
            if condition(Int(op >> 3) & 3) { pc = pop(); return 5 }
            return 2
        case 0xC1, 0xD1, 0xE1: setRP(Int(op >> 4) & 3, pop()); return 3
        case 0xF1: af = pop(); return 3
        case 0xC5, 0xD5, 0xE5: push(getRP(Int(op >> 4) & 3)); return 4
        case 0xF5: push(af); return 4
        case 0xC2, 0xCA, 0xD2, 0xDA:
            let target = fetch16()
            if condition(Int(op >> 3) & 3) { pc = target; return 4 }
            return 3
        case 0xC3: pc = fetch16(); return 4
        case 0xC4, 0xCC, 0xD4, 0xDC:
            let target = fetch16()
            if condition(Int(op >> 3) & 3) { push(pc); pc = target; return 6 }
            return 3
        case 0xCD:
            let target = fetch16()
            push(pc); pc = target
            return 6
        case 0xC6, 0xCE, 0xD6, 0xDE, 0xE6, 0xEE, 0xF6, 0xFE:
            alu(Int(op >> 3) & 7, fetch())
            return 2
        case 0xC7, 0xCF, 0xD7, 0xDF, 0xE7, 0xEF, 0xF7, 0xFF:
            push(pc)
            pc = UInt16(op & 0x38)
            return 4
        case 0xC9: pc = pop(); return 4
        case 0xD9: pc = pop(); ime = true; return 4
        case 0xCB: return executeCB(fetch())

        case 0xE0: write(0xFF00 | UInt16(fetch()), a); return 3
        case 0xF0: a = read(0xFF00 | UInt16(fetch())); return 3
        case 0xE2: write(0xFF00 | UInt16(c), a); return 2
        case 0xF2: a = read(0xFF00 | UInt16(c)); return 2
        case 0xEA: write(fetch16(), a); return 4
        case 0xFA: a = read(fetch16()); return 4
        case 0xE8: sp = spPlus(fetch()); return 4
        case 0xF8: hl = spPlus(fetch()); return 3
        case 0xE9: pc = hl; return 1
        case 0xF9: sp = hl; return 2
        case 0xF3: ime = false; eiCountdown = 0; return 1
        case 0xFB: eiCountdown = 2; return 1

        default: // Undefined opcodes lock up a real CPU; here they do nothing.
            return 1
        }
    }

    private func executeCB(_ op: UInt8) -> Int {
        let i = Int(op) & 7
        let v = getR(i)
        let memory = i == 6
        switch op >> 6 {
        case 0:
            var result: UInt8
            var carry: Bool
            switch (op >> 3) & 7 {
            case 0: carry = v & 0x80 != 0; result = v << 1 | (carry ? 1 : 0)                       // RLC
            case 1: carry = v & 1 != 0; result = v >> 1 | (carry ? 0x80 : 0)                       // RRC
            case 2: carry = v & 0x80 != 0; result = v << 1 | (f & SM83.flagC != 0 ? 1 : 0)         // RL
            case 3: carry = v & 1 != 0; result = v >> 1 | (f & SM83.flagC != 0 ? 0x80 : 0)         // RR
            case 4: carry = v & 0x80 != 0; result = v << 1                                         // SLA
            case 5: carry = v & 1 != 0; result = v >> 1 | (v & 0x80)                               // SRA
            case 6: carry = false; result = v << 4 | v >> 4                                        // SWAP
            default: carry = v & 1 != 0; result = v >> 1                                           // SRL
            }
            f = (result == 0 ? SM83.flagZ : 0) | (carry ? SM83.flagC : 0)
            setR(i, result)
            return memory ? 4 : 2
        case 1: // BIT
            f = (f & SM83.flagC) | SM83.flagH | (v & (1 << ((op >> 3) & 7)) == 0 ? SM83.flagZ : 0)
            return memory ? 3 : 2
        case 2: // RES
            setR(i, v & ~(1 << ((op >> 3) & 7)))
            return memory ? 4 : 2
        default: // SET
            setR(i, v | (1 << ((op >> 3) & 7)))
            return memory ? 4 : 2
        }
    }

    // MARK: - Save states

    func save(_ w: StateWriter) {
        for r in [a, f, b, c, d, e, h, l] { w.write(r) }
        w.write(sp); w.write(pc)
        w.write(ime); w.write(halted); w.write(haltBug); w.write(Int32(eiCountdown))
    }

    func restore(_ r: StateReader) throws {
        a = try r.read(); f = try r.read(); b = try r.read(); c = try r.read()
        d = try r.read(); e = try r.read(); h = try r.read(); l = try r.read()
        sp = try r.read(); pc = try r.read()
        ime = try r.readBool(); halted = try r.readBool(); haltBug = try r.readBool()
        eiCountdown = Int(try r.read() as Int32)
    }
}
