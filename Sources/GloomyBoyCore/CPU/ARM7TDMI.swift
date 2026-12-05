/// Processor modes (CPSR bits 0-4).
enum CPUMode: UInt32 {
    case user = 0x10, fiq = 0x11, irq = 0x12, supervisor = 0x13, abort = 0x17, undefined = 0x1B, system = 0x1F
}

/// ARM7TDMI interpreter (ARMv4T: ARM and Thumb instruction sets).
///
/// `r[15]` follows the hardware pipeline: while an instruction executes it holds that
/// instruction's address + 8 (ARM) or + 4 (Thumb). Writing the PC goes through `writePC`,
/// which refills the pipeline.
final class CPU {
    unowned(unsafe) let bus: Bus
    unowned(unsafe) let scheduler: Scheduler
    /// High-level BIOS; when nil, SWIs enter the real BIOS at 0x08.
    var hle: HLEBios?

    let r = UnsafeMutablePointer<UInt32>.allocate(capacity: 16)

    // Banked registers, indexed by `bankIndex`: 0 user/system, 1 FIQ, 2 IRQ, 3 SVC, 4 abort, 5 undefined.
    var bankR13 = [UInt32](repeating: 0, count: 6)
    var bankR14 = [UInt32](repeating: 0, count: 6)
    var spsrBank = [UInt32](repeating: 0, count: 6)
    var userHigh = [UInt32](repeating: 0, count: 5) // r8-r12 outside FIQ
    var fiqHigh = [UInt32](repeating: 0, count: 5)  // r8-r12 in FIQ

    // CPSR, split for speed.
    var n = false, z = false, c = false, v = false
    var irqDisabled = true, fiqDisabled = true
    var thumb = false
    var mode: UInt32 = CPUMode.supervisor.rawValue

    /// Set when the PC was written this instruction (pipeline refilled).
    var flushed = false
    /// Prefetched opcodes: [0] decodes next, [1] was fetched from r15 - 4 (ARM) or r15 - 2 (Thumb).
    var pipeline: (UInt32, UInt32) = (0, 0)

    init(bus: Bus, scheduler: Scheduler) {
        self.bus = bus
        self.scheduler = scheduler
        r.initialize(repeating: 0, count: 16)
    }

    deinit { r.deallocate() }

    // MARK: - Status registers

    var cpsr: UInt32 {
        var v = mode
        if self.n { v |= 1 << 31 }
        if z { v |= 1 << 30 }
        if c { v |= 1 << 29 }
        if self.v { v |= 1 << 28 }
        if irqDisabled { v |= 1 << 7 }
        if fiqDisabled { v |= 1 << 6 }
        if thumb { v |= 1 << 5 }
        return v
    }

    func setCPSR(_ value: UInt32) {
        switchMode(value & 0x1F)
        n = value & (1 << 31) != 0
        z = value & (1 << 30) != 0
        c = value & (1 << 29) != 0
        v = value & (1 << 28) != 0
        irqDisabled = value & (1 << 7) != 0
        fiqDisabled = value & (1 << 6) != 0
        thumb = value & (1 << 5) != 0
    }

    var spsr: UInt32 {
        get { let b = bankIndex(mode); return b == 0 ? cpsr : spsrBank[b] }
        set { let b = bankIndex(mode); if b != 0 { spsrBank[b] = newValue } }
    }

    @inline(__always) func bankIndex(_ m: UInt32) -> Int {
        switch m {
        case 0x11: return 1
        case 0x12: return 2
        case 0x13: return 3
        case 0x17: return 4
        case 0x1B: return 5
        default: return 0
        }
    }

    func switchMode(_ newMode: UInt32) {
        let old = mode
        mode = newMode
        let ob = bankIndex(old), nb = bankIndex(newMode)
        guard ob != nb else { return }
        bankR13[ob] = r[13]; bankR14[ob] = r[14]
        if old == CPUMode.fiq.rawValue {
            for i in 0..<5 { fiqHigh[i] = r[8 + i]; r[8 + i] = userHigh[i] }
        }
        if newMode == CPUMode.fiq.rawValue {
            for i in 0..<5 { userHigh[i] = r[8 + i]; r[8 + i] = fiqHigh[i] }
        }
        r[13] = bankR13[nb]; r[14] = bankR14[nb]
    }

    /// User-bank register access for LDM/STM with the S bit.
    func userReg(_ i: Int) -> UInt32 {
        if i >= 8 && i <= 12 && mode == CPUMode.fiq.rawValue { return userHigh[i - 8] }
        if (i == 13 || i == 14) && bankIndex(mode) != 0 { return i == 13 ? bankR13[0] : bankR14[0] }
        return r[i]
    }

    func setUserReg(_ i: Int, _ value: UInt32) {
        if i >= 8 && i <= 12 && mode == CPUMode.fiq.rawValue { userHigh[i - 8] = value; return }
        if (i == 13 || i == 14) && bankIndex(mode) != 0 {
            if i == 13 { bankR13[0] = value } else { bankR14[0] = value }
            return
        }
        r[i] = value
    }

    // MARK: - Pipeline

    @inline(__always)
    func writePC(_ value: UInt32) {
        if thumb {
            let target = value & ~1
            pipeline = (UInt32(bus.fetch16(target)), UInt32(bus.fetch16(target &+ 2)))
            r[15] = target &+ 4
        } else {
            let target = value & ~3
            pipeline = (bus.fetch32(target), bus.fetch32(target &+ 4))
            r[15] = target &+ 8
        }
        flushed = true
    }

    /// Address of the instruction currently executing.
    var currentInstructionAddress: UInt32 { thumb ? r[15] &- 4 : r[15] &- 8 }

    /// Makes the current instruction run again (used by HLE IntrWait).
    func repeatCurrentInstruction() { writePC(currentInstructionAddress) }

    /// Starts execution at `address` in the given state with an empty pipeline.
    func jump(to address: UInt32, thumb t: Bool) {
        thumb = t
        writePC(address)
        flushed = false
    }

    /// Executes one instruction. Like the hardware's three-stage pipeline, the instruction at
    /// r15 is fetched before the current one executes, so self-modifying code sees old opcodes.
    @inline(__always)
    func step() {
        if thumb {
            let op = UInt16(truncatingIfNeeded: pipeline.0)
            pipeline = (pipeline.1, UInt32(bus.fetch16(r[15])))
            executeThumb(op)
            if flushed { flushed = false } else { r[15] &+= 2 }
        } else {
            let op = pipeline.0
            pipeline = (pipeline.1, bus.fetch32(r[15]))
            let cond = op >> 28
            if cond == 0xE || conditionPassed(cond) { executeARM(op) }
            if flushed { flushed = false } else { r[15] &+= 4 }
        }
    }

    @inline(__always)
    func conditionPassed(_ cond: UInt32) -> Bool {
        switch cond {
        case 0x0: return z
        case 0x1: return !z
        case 0x2: return c
        case 0x3: return !c
        case 0x4: return n
        case 0x5: return !n
        case 0x6: return v
        case 0x7: return !v
        case 0x8: return c && !z
        case 0x9: return !c || z
        case 0xA: return n == v
        case 0xB: return n != v
        case 0xC: return !z && n == v
        case 0xD: return z || n != v
        case 0xE: return true
        default: return false
        }
    }

    // MARK: - Exceptions

    func exception(vector: UInt32, mode newMode: CPUMode, returnAddress: UInt32) {
        let old = cpsr
        switchMode(newMode.rawValue)
        spsrBank[bankIndex(newMode.rawValue)] = old
        r[14] = returnAddress
        thumb = false
        irqDisabled = true
        if newMode == .fiq { fiqDisabled = true }
        writePC(vector)
        flushed = false
    }

    /// Takes an IRQ between instructions. LR = next instruction + 4.
    func serviceIRQ() {
        let ret = thumb ? r[15] : r[15] &- 4
        exception(vector: 0x18, mode: .irq, returnAddress: ret)
    }

    func softwareInterrupt(_ comment: UInt32) {
        if let hle, hle.handle(Int(comment), cpu: self) { return }
        let ret = thumb ? r[15] &- 2 : r[15] &- 4
        exception(vector: 0x08, mode: .supervisor, returnAddress: ret)
        flushed = true
    }

    func undefinedInstruction() {
        let ret = thumb ? r[15] &- 2 : r[15] &- 4
        exception(vector: 0x04, mode: .undefined, returnAddress: ret)
        flushed = true
    }

    // MARK: - Shared ALU helpers

    @inline(__always) func setNZ(_ value: UInt32) {
        n = value >> 31 != 0
        z = value == 0
    }

    @inline(__always) func add(_ a: UInt32, _ b: UInt32, carry: Bool, setFlags: Bool) -> UInt32 {
        let wide = UInt64(a) &+ UInt64(b) &+ (carry ? 1 : 0)
        let res = UInt32(truncatingIfNeeded: wide)
        if setFlags {
            setNZ(res)
            c = wide > 0xFFFF_FFFF
            v = (~(a ^ b) & (a ^ res)) >> 31 != 0
        }
        return res
    }

    /// a - b - !carry (carry = true means no borrow).
    @inline(__always) func sub(_ a: UInt32, _ b: UInt32, carry: Bool, setFlags: Bool) -> UInt32 {
        let borrow: UInt32 = carry ? 0 : 1
        let res = a &- b &- borrow
        if setFlags {
            setNZ(res)
            c = UInt64(a) >= UInt64(b) &+ UInt64(borrow)
            v = ((a ^ b) & (a ^ res)) >> 31 != 0
        }
        return res
    }

    /// Barrel shifter with an immediate amount (encodings where 0 means 32 or RRX).
    @inline(__always) func shiftImmediate(_ value: UInt32, type: UInt32, amount: UInt32, carry: inout Bool) -> UInt32 {
        switch type {
        case 0:
            if amount == 0 { return value }
            carry = (value &>> (32 - amount)) & 1 != 0
            return value &<< amount
        case 1:
            if amount == 0 { carry = value >> 31 != 0; return 0 }
            carry = (value &>> (amount - 1)) & 1 != 0
            return value &>> amount
        case 2:
            if amount == 0 {
                carry = value >> 31 != 0
                return carry ? 0xFFFF_FFFF : 0
            }
            carry = (value &>> (amount - 1)) & 1 != 0
            return UInt32(bitPattern: Int32(bitPattern: value) &>> Int32(amount))
        default:
            if amount == 0 { // RRX
                let res = (c ? 0x8000_0000 : 0) | (value >> 1)
                carry = value & 1 != 0
                return res
            }
            carry = (value &>> (amount - 1)) & 1 != 0
            return (value &>> amount) | (value &<< (32 - amount))
        }
    }

    /// Barrel shifter with a register amount (bottom byte of Rs).
    @inline(__always) func shiftRegister(_ value: UInt32, type: UInt32, amount: UInt32, carry: inout Bool) -> UInt32 {
        if amount == 0 { return value }
        switch type {
        case 0:
            if amount < 32 { carry = (value &>> (32 - amount)) & 1 != 0; return value &<< amount }
            carry = amount == 32 ? value & 1 != 0 : false
            return 0
        case 1:
            if amount < 32 { carry = (value &>> (amount - 1)) & 1 != 0; return value &>> amount }
            carry = amount == 32 ? value >> 31 != 0 : false
            return 0
        case 2:
            if amount < 32 {
                carry = (value &>> (amount - 1)) & 1 != 0
                return UInt32(bitPattern: Int32(bitPattern: value) &>> Int32(amount))
            }
            carry = value >> 31 != 0
            return carry ? 0xFFFF_FFFF : 0
        default:
            let a = amount & 31
            if a == 0 { carry = value >> 31 != 0; return value }
            carry = (value &>> (a - 1)) & 1 != 0
            return (value &>> a) | (value &<< (32 - a))
        }
    }

    /// Internal cycles for a multiply by `rs` (early termination on the multiplier's top bytes).
    @inline(__always) func multiplyCycles(_ rs: UInt32, signed: Bool) -> Int {
        var m = rs
        if signed && m >> 31 != 0 { m = ~m }
        if m >> 8 == 0 { return 1 }
        if m >> 16 == 0 { return 2 }
        if m >> 24 == 0 { return 3 }
        return 4
    }

    @inline(__always) func idle(_ cycles: Int = 1) { scheduler.advance(cycles) }

    // MARK: - Reset

    func reset() {
        for i in 0..<16 { r[i] = 0 }
        for i in 0..<6 { bankR13[i] = 0; bankR14[i] = 0; spsrBank[i] = 0 }
        for i in 0..<5 { userHigh[i] = 0; fiqHigh[i] = 0 }
        n = false; z = false; c = false; v = false
        irqDisabled = true; fiqDisabled = true; thumb = false
        mode = CPUMode.supervisor.rawValue
        flushed = false
    }

    // MARK: - Save state

    func save(_ w: StateWriter) {
        for i in 0..<16 { w.write(r[i]) }
        for a in [bankR13, bankR14, spsrBank, userHigh, fiqHigh] { for x in a { w.write(x) } }
        w.write(cpsr)
        w.write(pipeline.0); w.write(pipeline.1)
    }

    func load(_ rd: StateReader) throws {
        for i in 0..<16 { r[i] = try rd.read() }
        for i in 0..<6 { bankR13[i] = try rd.read() }
        for i in 0..<6 { bankR14[i] = try rd.read() }
        for i in 0..<6 { spsrBank[i] = try rd.read() }
        for i in 0..<5 { userHigh[i] = try rd.read() }
        for i in 0..<5 { fiqHigh[i] = try rd.read() }
        let saved: UInt32 = try rd.read()
        // Restore CPSR without banking: the registers above are already in place for its mode.
        mode = saved & 0x1F
        setCPSR(saved)
        pipeline = (try rd.read(), try rd.read())
        flushed = false
    }
}
