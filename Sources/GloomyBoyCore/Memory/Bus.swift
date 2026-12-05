/// The GBA memory map. All reads and writes from the CPU and DMA go through here,
/// and each access charges its wait states to the scheduler clock.
final class Bus {
    // Memory regions (little-endian, accessed directly as raw pointers).
    let bios = UnsafeMutableRawPointer.allocate(byteCount: 0x4000, alignment: 4)
    let ewram = UnsafeMutableRawPointer.allocate(byteCount: 0x40000, alignment: 4)
    let iwram = UnsafeMutableRawPointer.allocate(byteCount: 0x8000, alignment: 4)
    let io = UnsafeMutableRawPointer.allocate(byteCount: 0x400, alignment: 4)
    let palette = UnsafeMutableRawPointer.allocate(byteCount: 0x400, alignment: 4)
    let vram = UnsafeMutableRawPointer.allocate(byteCount: 0x18000, alignment: 4)
    let oam = UnsafeMutableRawPointer.allocate(byteCount: 0x400, alignment: 4)

    unowned(unsafe) let scheduler: Scheduler
    unowned(unsafe) let irq: InterruptController
    unowned(unsafe) var cart: Cartridge!
    unowned(unsafe) var ppu: PPU!
    unowned(unsafe) var apu: APU!
    unowned(unsafe) var dma: DMAController!
    unowned(unsafe) var timers: Timers!
    unowned(unsafe) var keypad: Keypad!

    private var rom: UnsafeMutableRawPointer!

    /// Value seen on the bus for unmapped reads: the last opcode the CPU fetched.
    var openBus: UInt32 = 0
    /// Last opcode word fetched from BIOS; BIOS reads return it while executing elsewhere.
    var biosLatch: UInt32 = 0xE129_F000
    /// True while the CPU is executing from BIOS, which unlocks BIOS data reads.
    var executingBIOS = false

    // Wait-state tables indexed by address bits 24-27.
    private var n16 = [Int](repeating: 1, count: 16)
    private var s16 = [Int](repeating: 1, count: 16)
    private var n32 = [Int](repeating: 1, count: 16)
    private var s32 = [Int](repeating: 1, count: 16)
    /// Sequential code fetch cost, which the prefetch buffer lowers for ROM.
    private var fetch16Cost = [Int](repeating: 1, count: 16)
    private var fetch32Cost = [Int](repeating: 1, count: 16)
    private(set) var waitcnt: UInt16 = 0

    init(scheduler: Scheduler, irq: InterruptController) {
        self.scheduler = scheduler
        self.irq = irq
        for (p, n) in [(bios, 0x4000), (ewram, 0x40000), (iwram, 0x8000), (io, 0x400),
                       (palette, 0x400), (vram, 0x18000), (oam, 0x400)] {
            p.initializeMemory(as: UInt8.self, repeating: 0, count: n)
        }
        setWaitControl(0)
    }

    deinit {
        for p in [bios, ewram, iwram, io, palette, vram, oam] { p.deallocate() }
    }

    func attach(cart: Cartridge) {
        self.cart = cart
        rom = UnsafeMutableRawPointer(cart.rom)
    }

    func resetMemory() {
        ewram.initializeMemory(as: UInt8.self, repeating: 0, count: 0x40000)
        iwram.initializeMemory(as: UInt8.self, repeating: 0, count: 0x8000)
        io.initializeMemory(as: UInt8.self, repeating: 0, count: 0x400)
        palette.initializeMemory(as: UInt8.self, repeating: 0, count: 0x400)
        vram.initializeMemory(as: UInt8.self, repeating: 0, count: 0x18000)
        oam.initializeMemory(as: UInt8.self, repeating: 0, count: 0x400)
        setWaitControl(0)
    }

    // MARK: - Wait states

    func setWaitControl(_ value: UInt16) {
        waitcnt = value & 0x5FFF
        let nTable = [4, 3, 2, 8]
        let sram = 1 + nTable[Int(value & 3)]
        let ws: [(n: Int, s: Int)] = [
            (nTable[Int(value >> 2) & 3], value & 0x10 != 0 ? 1 : 2),
            (nTable[Int(value >> 5) & 3], value & 0x80 != 0 ? 1 : 4),
            (nTable[Int(value >> 8) & 3], value & 0x400 != 0 ? 1 : 8),
        ]
        let prefetch = value & 0x4000 != 0
        for r in 0..<16 {
            switch r {
            case 2: n16[r] = 3; s16[r] = 3; n32[r] = 6; s32[r] = 6
            case 5, 6: n16[r] = 1; s16[r] = 1; n32[r] = 2; s32[r] = 2
            case 8...13:
                let w = ws[(r - 8) / 2]
                n16[r] = 1 + w.n; s16[r] = 1 + w.s
                n32[r] = n16[r] + s16[r]; s32[r] = 2 * s16[r]
            case 14, 15: n16[r] = sram; s16[r] = sram; n32[r] = sram; s32[r] = sram
            default: n16[r] = 1; s16[r] = 1; n32[r] = 1; s32[r] = 1
            }
            let isROM = (8...13).contains(r)
            fetch16Cost[r] = isROM && prefetch ? 1 : s16[r]
            fetch32Cost[r] = isROM && prefetch ? 2 : s32[r]
        }
    }

    @inline(__always) private func region(_ addr: UInt32) -> Int { Int((addr >> 24) & 0xF) }

    /// Charges the refill after a branch: one non-sequential fetch.
    @inline(__always) func chargeBranch(_ addr: UInt32, thumb: Bool) {
        let r = region(addr)
        scheduler.advance(thumb ? n16[r] : n32[r])
    }

    // MARK: - CPU code fetches (sequential timing)

    @inline(__always)
    func fetch32(_ addr: UInt32) -> UInt32 {
        let r = region(addr)
        scheduler.advance(fetch32Cost[r])
        let v: UInt32
        if addr < 0x4000 {
            v = bios.load(fromByteOffset: Int(addr & 0x3FFC), as: UInt32.self)
            biosLatch = v
            executingBIOS = true
        } else {
            executingBIOS = false
            v = load32(addr & ~3)
        }
        openBus = v
        return v
    }

    @inline(__always)
    func fetch16(_ addr: UInt32) -> UInt16 {
        let r = region(addr)
        scheduler.advance(fetch16Cost[r])
        let v: UInt16
        if addr < 0x4000 {
            v = bios.load(fromByteOffset: Int(addr & 0x3FFE), as: UInt16.self)
            biosLatch = bios.load(fromByteOffset: Int(addr & 0x3FFC), as: UInt32.self)
            executingBIOS = true
        } else {
            executingBIOS = false
            v = load16(addr & ~1)
        }
        openBus = UInt32(v) | UInt32(v) << 16
        return v
    }

    // MARK: - Timed data access (CPU and DMA)

    // The save chip sits on an 8-bit bus: wider accesses use the exact (unaligned) address.

    @inline(__always) func read32(_ addr: UInt32) -> UInt32 {
        scheduler.advance(n32[region(addr)])
        if addr >> 25 == 0x07 { return UInt32(backupRead(addr)) &* 0x0101_0101 }
        return load32(addr & ~3)
    }

    @inline(__always) func read16(_ addr: UInt32) -> UInt16 {
        scheduler.advance(n16[region(addr)])
        if addr >> 25 == 0x07 { return UInt16(backupRead(addr)) &* 0x0101 }
        return load16(addr & ~1)
    }

    @inline(__always) func read8(_ addr: UInt32) -> UInt8 {
        scheduler.advance(n16[region(addr)])
        return load8(addr)
    }

    @inline(__always) func write32(_ addr: UInt32, _ value: UInt32) {
        scheduler.advance(n32[region(addr)])
        if addr >> 25 == 0x07 { backupWrite(addr, UInt8(truncatingIfNeeded: value >> ((addr & 3) * 8))); return }
        store32(addr & ~3, value)
    }

    @inline(__always) func write16(_ addr: UInt32, _ value: UInt16) {
        scheduler.advance(n16[region(addr)])
        if addr >> 25 == 0x07 { backupWrite(addr, UInt8(truncatingIfNeeded: value >> ((addr & 1) * 8))); return }
        store16(addr & ~1, value)
    }

    @inline(__always) func write8(_ addr: UInt32, _ value: UInt8) {
        scheduler.advance(n16[region(addr)])
        store8(addr, value)
    }

    /// Cost of one DMA unit at `addr` (sequential when `seq`).
    @inline(__always) func accessCost(_ addr: UInt32, word: Bool, seq: Bool) -> Int {
        let r = region(addr)
        return word ? (seq ? s32[r] : n32[r]) : (seq ? s16[r] : n16[r])
    }

    // MARK: - Untimed access

    @inline(__always) private func vramOffset(_ addr: UInt32) -> Int {
        var o = Int(addr & 0x1FFFF)
        if o >= 0x18000 { o -= 0x8000 }
        return o
    }

    @inline(__always) private func biosRead32(_ a: UInt32) -> UInt32 {
        executingBIOS ? bios.load(fromByteOffset: Int(a & 0x3FFC), as: UInt32.self) : biosLatch
    }

    func load32(_ a: UInt32) -> UInt32 {
        switch a >> 24 {
        case 0x00: return a < 0x4000 ? biosRead32(a) : openBus
        case 0x02: return ewram.load(fromByteOffset: Int(a & 0x3FFFC), as: UInt32.self)
        case 0x03: return iwram.load(fromByteOffset: Int(a & 0x7FFC), as: UInt32.self)
        case 0x04: return UInt32(ioRead16(a & 0xFFFF_FFFC)) | UInt32(ioRead16((a & 0xFFFF_FFFC) + 2)) << 16
        case 0x05: return palette.load(fromByteOffset: Int(a & 0x3FC), as: UInt32.self)
        case 0x06: return vram.load(fromByteOffset: vramOffset(a & ~3), as: UInt32.self)
        case 0x07: return oam.load(fromByteOffset: Int(a & 0x3FC), as: UInt32.self)
        case 0x08...0x0C:
            return rom.load(fromByteOffset: Int(a & 0x1FF_FFFC), as: UInt32.self)
        case 0x0D:
            if cart.isEEPROM(a), let e = cart.eeprom { return UInt32(e.readBit()) }
            return rom.load(fromByteOffset: Int(a & 0x1FF_FFFC), as: UInt32.self)
        case 0x0E, 0x0F:
            return UInt32(backupRead(a)) &* 0x0101_0101
        default: return openBus
        }
    }

    func load16(_ a: UInt32) -> UInt16 {
        switch a >> 24 {
        case 0x00:
            guard a < 0x4000 else { return UInt16(truncatingIfNeeded: openBus >> ((a & 2) * 8)) }
            return UInt16(truncatingIfNeeded: biosRead32(a) >> ((a & 2) * 8))
        case 0x02: return ewram.load(fromByteOffset: Int(a & 0x3FFFE), as: UInt16.self)
        case 0x03: return iwram.load(fromByteOffset: Int(a & 0x7FFE), as: UInt16.self)
        case 0x04: return ioRead16(a)
        case 0x05: return palette.load(fromByteOffset: Int(a & 0x3FE), as: UInt16.self)
        case 0x06: return vram.load(fromByteOffset: vramOffset(a), as: UInt16.self)
        case 0x07: return oam.load(fromByteOffset: Int(a & 0x3FE), as: UInt16.self)
        case 0x08...0x0C:
            return rom.load(fromByteOffset: Int(a & 0x1FF_FFFE), as: UInt16.self)
        case 0x0D:
            if cart.isEEPROM(a), let e = cart.eeprom { return e.readBit() }
            return rom.load(fromByteOffset: Int(a & 0x1FF_FFFE), as: UInt16.self)
        case 0x0E, 0x0F:
            return UInt16(backupRead(a)) &* 0x0101
        default: return UInt16(truncatingIfNeeded: openBus >> ((a & 2) * 8))
        }
    }

    func load8(_ a: UInt32) -> UInt8 {
        switch a >> 24 {
        case 0x0E, 0x0F: return backupRead(a)
        default: return UInt8(truncatingIfNeeded: load16(a & ~1) >> ((a & 1) * 8))
        }
    }

    func store32(_ a: UInt32, _ v: UInt32) {
        switch a >> 24 {
        case 0x02: ewram.storeBytes(of: v, toByteOffset: Int(a & 0x3FFFC), as: UInt32.self)
        case 0x03: iwram.storeBytes(of: v, toByteOffset: Int(a & 0x7FFC), as: UInt32.self)
        case 0x04:
            ioWrite16(a, UInt16(truncatingIfNeeded: v))
            ioWrite16(a + 2, UInt16(truncatingIfNeeded: v >> 16))
        case 0x05: palette.storeBytes(of: v, toByteOffset: Int(a & 0x3FC), as: UInt32.self)
        case 0x06: vram.storeBytes(of: v, toByteOffset: vramOffset(a), as: UInt32.self)
        case 0x07: oam.storeBytes(of: v, toByteOffset: Int(a & 0x3FC), as: UInt32.self)
        case 0x08:
            if let g = cart.gpio, GPIO.isRegister(a) {
                g.write(a, UInt16(truncatingIfNeeded: v))
                if GPIO.isRegister(a + 2) { g.write(a + 2, UInt16(truncatingIfNeeded: v >> 16)) }
            }
        case 0x0D: if cart.isEEPROM(a), let e = cart.eeprom { e.writeBit(UInt16(truncatingIfNeeded: v)) }
        case 0x0E, 0x0F: backupWrite(a, UInt8(truncatingIfNeeded: v >> ((a & 3) * 8)))
        default: break
        }
    }

    func store16(_ a: UInt32, _ v: UInt16) {
        switch a >> 24 {
        case 0x02: ewram.storeBytes(of: v, toByteOffset: Int(a & 0x3FFFE), as: UInt16.self)
        case 0x03: iwram.storeBytes(of: v, toByteOffset: Int(a & 0x7FFE), as: UInt16.self)
        case 0x04: ioWrite16(a, v)
        case 0x05: palette.storeBytes(of: v, toByteOffset: Int(a & 0x3FE), as: UInt16.self)
        case 0x06: vram.storeBytes(of: v, toByteOffset: vramOffset(a), as: UInt16.self)
        case 0x07: oam.storeBytes(of: v, toByteOffset: Int(a & 0x3FE), as: UInt16.self)
        case 0x08: if let g = cart.gpio, GPIO.isRegister(a) { g.write(a, v) }
        case 0x0D: if cart.isEEPROM(a), let e = cart.eeprom { e.writeBit(v) }
        case 0x0E, 0x0F: backupWrite(a, UInt8(truncatingIfNeeded: v >> ((a & 1) * 8)))
        default: break
        }
    }

    func store8(_ a: UInt32, _ v: UInt8) {
        switch a >> 24 {
        case 0x02: ewram.storeBytes(of: v, toByteOffset: Int(a & 0x3FFFF), as: UInt8.self)
        case 0x03: iwram.storeBytes(of: v, toByteOffset: Int(a & 0x7FFF), as: UInt8.self)
        case 0x04: ioWrite8(a, v)
        case 0x05:
            // 8-bit palette writes fill both bytes of the halfword.
            palette.storeBytes(of: UInt16(v) &* 0x0101, toByteOffset: Int(a & 0x3FE), as: UInt16.self)
        case 0x06:
            // 8-bit VRAM writes: BG area fills the halfword; OBJ area ignores them.
            let o = vramOffset(a)
            let objStart = ppu.bitmapMode ? 0x14000 : 0x10000
            if o < objStart { vram.storeBytes(of: UInt16(v) &* 0x0101, toByteOffset: o & ~1, as: UInt16.self) }
        case 0x08: if let g = cart.gpio, GPIO.isRegister(a) { g.write8(a, v) }
        case 0x0E, 0x0F: backupWrite(a, v)
        default: break // OAM ignores byte writes; ROM is read-only
        }
    }

    @inline(__always) private func backupRead(_ a: UInt32) -> UInt8 {
        guard let b = cart.backup, cart.eeprom == nil else { return 0xFF }
        return b.read8(a)
    }

    @inline(__always) private func backupWrite(_ a: UInt32, _ v: UInt8) {
        guard let b = cart.backup, cart.eeprom == nil else { return }
        b.write8(a, v)
    }

    // MARK: - I/O registers

    @inline(__always) func io16(_ offset: Int) -> UInt16 { io.load(fromByteOffset: offset, as: UInt16.self) }
    @inline(__always) func setIO16(_ offset: Int, _ v: UInt16) { io.storeBytes(of: v, toByteOffset: offset, as: UInt16.self) }

    func ioRead16(_ addr: UInt32) -> UInt16 {
        let o = Int(addr & 0x00FF_FFFE)
        guard o < 0x400 else { return UInt16(truncatingIfNeeded: openBus >> ((addr & 2) * 8)) }
        switch o {
        case 0x000..<0x060: return ppu.read16(o)
        case 0x060..<0x0B0: return apu.read16(o)
        case 0x0B0..<0x0E0: return dma.read16(o)
        case 0x100..<0x110: return timers.read16(o)
        case 0x130: return keypad.keyinput
        case 0x132: return keypad.keycnt
        case 0x134: return io16(o) | 0x8000 // RCNT: general-purpose mode, SI high
        case 0x200: return irq.ie
        case 0x202: return irq.iflags
        case 0x204: return waitcnt
        case 0x208: return irq.ime ? 1 : 0
        case 0x20A, 0x206: return 0
        case 0x300: return io16(o) & 0x00FF
        default:
            if o >= 0x110 && o < 0x130 || o >= 0x210 { return 0 }
            return io16(o)
        }
    }

    func ioWrite16(_ addr: UInt32, _ v: UInt16) {
        let o = Int(addr & 0x00FF_FFFE)
        guard o < 0x400 else { return }
        switch o {
        case 0x000..<0x060: ppu.write16(o, v)
        case 0x060..<0x0B0: apu.write16(o, v)
        case 0x0B0..<0x0E0: dma.write16(o, v)
        case 0x100..<0x110: timers.write16(o, v)
        case 0x130: break
        case 0x132: keypad.keycnt = v & 0xC3FF; setIO16(o, v & 0xC3FF)
        case 0x200: irq.ie = v & 0x3FFF; setIO16(o, v & 0x3FFF)
        case 0x202: irq.acknowledge(v)
        case 0x204: setWaitControl(v); setIO16(o, waitcnt)
        case 0x208: irq.ime = v & 1 != 0; setIO16(o, v & 1)
        case 0x300:
            ioWrite8(addr, UInt8(truncatingIfNeeded: v))
            ioWrite8(addr + 1, UInt8(truncatingIfNeeded: v >> 8))
        default: setIO16(o, v)
        }
    }

    func ioWrite8(_ addr: UInt32, _ v: UInt8) {
        let o = Int(addr & 0x00FF_FFFF)
        guard o < 0x400 else { return }
        switch o {
        case 0x0A0...0x0A7: apu.writeFIFO8(o, v)
        case 0x202, 0x203: irq.acknowledge(UInt16(v) << ((o & 1) * 8))
        case 0x300: io.storeBytes(of: v & 1, toByteOffset: o, as: UInt8.self)
        case 0x301:
            // HALTCNT: bit 7 selects stop, which we treat like halt.
            if !irq.pending { irq.halted = true }
        default:
            let base = o & ~1
            var cur = io16(base)
            if o & 1 == 0 { cur = (cur & 0xFF00) | UInt16(v) } else { cur = (cur & 0x00FF) | UInt16(v) << 8 }
            ioWrite16(UInt32(0x0400_0000 + base), cur)
        }
    }

    // MARK: - Save state

    func save(_ w: StateWriter) {
        w.write(bytes: ewram, count: 0x40000); w.write(bytes: iwram, count: 0x8000)
        w.write(bytes: io, count: 0x400); w.write(bytes: palette, count: 0x400)
        w.write(bytes: vram, count: 0x18000); w.write(bytes: oam, count: 0x400)
        w.write(openBus); w.write(biosLatch); w.write(executingBIOS); w.write(waitcnt)
    }

    func load(_ r: StateReader) throws {
        try r.read(into: ewram, count: 0x40000); try r.read(into: iwram, count: 0x8000)
        try r.read(into: io, count: 0x400); try r.read(into: palette, count: 0x400)
        try r.read(into: vram, count: 0x18000); try r.read(into: oam, count: 0x400)
        openBus = try r.read(); biosLatch = try r.read(); executingBIOS = try r.readBool()
        setWaitControl(try r.read())
    }
}
