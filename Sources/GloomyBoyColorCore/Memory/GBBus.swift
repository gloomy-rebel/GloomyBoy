import GloomyBoyCore

/// The Game Boy memory map and I/O registers, plus the devices behind them.
final class GBBus {
    let cart: GBCartridge
    /// True when the console runs in Color mode (the game has Color features).
    let isColor: Bool

    let vram = UnsafeMutablePointer<UInt8>.allocate(capacity: 0x4000)
    let wram = UnsafeMutablePointer<UInt8>.allocate(capacity: 0x8000)
    let oam = UnsafeMutablePointer<UInt8>.allocate(capacity: 0xA0)
    let hram = UnsafeMutablePointer<UInt8>.allocate(capacity: 0x80)

    var vramBank = 0
    var wramBank = 1
    var interruptFlag: UInt8 = 0xE1
    var interruptEnable: UInt8 = 0

    var ppu: GBPPU!
    var apu: GBAPU!
    let timer = GBTimer()
    let joypad = GBJoypad()
    let serial = GBSerial()

    // Color-only features
    var doubleSpeed = false
    private var speedArmed = false
    private var hdmaSource: UInt16 = 0
    private var hdmaDest: UInt16 = 0
    private var hdmaLength = 0 // blocks of 16 bytes left, minus one when reading
    private(set) var hdmaActive = false
    /// Cycles the CPU spends stalled by DMA; the frame loop adds them to the clock.
    var extraCycles = 0

    init(cart: GBCartridge, audio: AudioRingBuffer) {
        self.cart = cart
        isColor = cart.supportsColor
        ppu = GBPPU(bus: self)
        apu = GBAPU(output: audio)
        timer.bus = self
        joypad.bus = self
        serial.bus = self
        reset()
    }

    deinit {
        vram.deallocate(); wram.deallocate(); oam.deallocate(); hram.deallocate()
    }

    /// Memory and registers as left by the boot ROM.
    func reset() {
        vram.initialize(repeating: 0, count: 0x4000)
        wram.initialize(repeating: 0, count: 0x8000)
        oam.initialize(repeating: 0, count: 0xA0)
        hram.initialize(repeating: 0, count: 0x80)
        vramBank = 0; wramBank = 1
        interruptFlag = 0xE1; interruptEnable = 0
        doubleSpeed = false; speedArmed = false
        hdmaActive = false; hdmaLength = 0x7F; extraCycles = 0
        timer.reset(color: isColor)
        joypad.reset()
        serial.reset()
        ppu.reset()
        apu.reset()
    }

    func request(_ interrupt: UInt8) { interruptFlag |= interrupt }

    /// Advances every device by `cycles` CPU clock cycles.
    func tick(_ cycles: Int) {
        timer.advance(cycles)
        serial.advance(cycles)
        let dots = doubleSpeed ? cycles >> 1 : cycles
        ppu.advance(dots)
        apu.advance(dots)
    }

    /// The STOP instruction: on Color hardware with a speed switch armed, it changes the speed.
    func stop() {
        guard isColor, speedArmed else { return }
        doubleSpeed.toggle()
        speedArmed = false
        timer.resetDivider()
    }

    // MARK: - Reads

    func read(_ address: UInt16) -> UInt8 {
        switch address >> 12 {
        case 0x0...0x7: return cart.readROM(Int(address))
        case 0x8, 0x9: return ppu.vramBlocked ? 0xFF : vram[vramBank << 13 | Int(address & 0x1FFF)]
        case 0xA, 0xB: return cart.readRAM(Int(address & 0x1FFF))
        case 0xC, 0xE: return wram[Int(address & 0x0FFF)]
        case 0xD: return wram[wramBank << 12 | Int(address & 0x0FFF)]
        default:
            switch address {
            case 0xF000...0xFDFF: return wram[wramBank << 12 | Int(address & 0x0FFF)]
            case 0xFE00...0xFE9F: return ppu.oamBlocked ? 0xFF : oam[Int(address - 0xFE00)]
            case 0xFEA0...0xFEFF: return 0
            case 0xFF00...0xFF7F: return readIO(address)
            case 0xFF80...0xFFFE: return hram[Int(address - 0xFF00)]
            default: return interruptEnable
            }
        }
    }

    private func readIO(_ address: UInt16) -> UInt8 {
        switch address {
        case 0xFF00: return joypad.read()
        case 0xFF01, 0xFF02: return serial.read(address)
        case 0xFF04...0xFF07: return timer.read(address)
        case 0xFF0F: return interruptFlag | 0xE0
        case 0xFF10...0xFF3F: return apu.read(address)
        case 0xFF40...0xFF4B: return ppu.read(address)
        default: break
        }
        guard isColor else { return 0xFF }
        switch address {
        case 0xFF4D: return 0x7E | (doubleSpeed ? 0x80 : 0) | (speedArmed ? 1 : 0)
        case 0xFF4F: return 0xFE | UInt8(vramBank)
        case 0xFF55: return hdmaActive ? UInt8(hdmaLength & 0x7F) : 0xFF
        case 0xFF68...0xFF6C: return ppu.read(address)
        case 0xFF70: return 0xF8 | UInt8(wramBank)
        case 0xFF76, 0xFF77: return 0
        default: return 0xFF
        }
    }

    // MARK: - Writes

    func write(_ address: UInt16, _ value: UInt8) {
        switch address >> 12 {
        case 0x0...0x7: cart.writeControl(Int(address), value)
        case 0x8, 0x9: if !ppu.vramBlocked { vram[vramBank << 13 | Int(address & 0x1FFF)] = value }
        case 0xA, 0xB: cart.writeRAM(Int(address & 0x1FFF), value)
        case 0xC, 0xE: wram[Int(address & 0x0FFF)] = value
        case 0xD: wram[wramBank << 12 | Int(address & 0x0FFF)] = value
        default:
            switch address {
            case 0xF000...0xFDFF: wram[wramBank << 12 | Int(address & 0x0FFF)] = value
            case 0xFE00...0xFE9F: if !ppu.oamBlocked { oam[Int(address - 0xFE00)] = value }
            case 0xFEA0...0xFEFF: break
            case 0xFF00...0xFF7F: writeIO(address, value)
            case 0xFF80...0xFFFE: hram[Int(address - 0xFF00)] = value
            default: interruptEnable = value
            }
        }
    }

    private func writeIO(_ address: UInt16, _ value: UInt8) {
        switch address {
        case 0xFF00: joypad.write(value)
        case 0xFF01, 0xFF02: serial.write(address, value)
        case 0xFF04...0xFF07: timer.write(address, value)
        case 0xFF0F: interruptFlag = value & 0x1F | 0xE0
        case 0xFF10...0xFF3F: apu.write(address, value)
        case 0xFF46: oamDMA(value)
        case 0xFF40...0xFF4B: ppu.write(address, value)
        default: break
        }
        guard isColor else { return }
        switch address {
        case 0xFF4D: speedArmed = value & 1 != 0
        case 0xFF4F: vramBank = Int(value & 1)
        case 0xFF51: hdmaSource = UInt16(value) << 8 | hdmaSource & 0xFF
        case 0xFF52: hdmaSource = hdmaSource & 0xFF00 | UInt16(value & 0xF0)
        case 0xFF53: hdmaDest = UInt16(value & 0x1F) << 8 | hdmaDest & 0xFF
        case 0xFF54: hdmaDest = hdmaDest & 0xFF00 | UInt16(value & 0xF0)
        case 0xFF55: startHDMA(value)
        case 0xFF68...0xFF6C: ppu.write(address, value)
        case 0xFF70: wramBank = value & 7 == 0 ? 1 : Int(value & 7)
        default: break
        }
    }

    /// OAM DMA: copies 160 bytes to sprite memory. Done at once rather than over 160 cycles.
    private func oamDMA(_ value: UInt8) {
        let source = UInt16(min(value, 0xDF)) << 8
        for i in 0..<0xA0 { oam[i] = read(source + UInt16(i)) }
        ppu.dma = value
    }

    // MARK: - Color DMA (HDMA)

    private func startHDMA(_ value: UInt8) {
        let blocks = Int(value & 0x7F) + 1
        if hdmaActive && value & 0x80 == 0 {
            hdmaActive = false // writing 0 stops a running HBlank transfer
            return
        }
        hdmaLength = blocks - 1
        if value & 0x80 == 0 {
            for _ in 0..<blocks { copyHDMABlock() }
            hdmaLength = 0x7F
            hdmaActive = false
        } else {
            hdmaActive = true
            // Starting during HBlank transfers the first block straight away.
            if ppu.inHBlank { hdmaHBlank() }
        }
    }

    private func copyHDMABlock() {
        for _ in 0..<16 {
            let byte = read(hdmaSource)
            vram[vramBank << 13 | Int(hdmaDest & 0x1FFF)] = byte
            hdmaSource &+= 1; hdmaDest &+= 1
        }
        extraCycles += 32
    }

    /// Called by the video unit at the start of every HBlank on a visible line.
    func hdmaHBlank() {
        guard hdmaActive else { return }
        copyHDMABlock()
        if hdmaLength == 0 {
            hdmaActive = false
            hdmaLength = 0x7F
        } else {
            hdmaLength -= 1
        }
    }

    // MARK: - Save states

    func save(_ w: StateWriter) {
        w.write(bytes: vram, count: 0x4000)
        w.write(bytes: wram, count: 0x8000)
        w.write(bytes: oam, count: 0xA0)
        w.write(bytes: hram, count: 0x80)
        w.write(Int32(vramBank)); w.write(Int32(wramBank))
        w.write(interruptFlag); w.write(interruptEnable)
        w.write(doubleSpeed); w.write(speedArmed)
        w.write(hdmaSource); w.write(hdmaDest); w.write(Int32(hdmaLength)); w.write(hdmaActive)
        timer.save(w); joypad.save(w); serial.save(w); ppu.save(w); apu.save(w)
    }

    func restore(_ r: StateReader) throws {
        try r.read(into: vram, count: 0x4000)
        try r.read(into: wram, count: 0x8000)
        try r.read(into: oam, count: 0xA0)
        try r.read(into: hram, count: 0x80)
        vramBank = Int(try r.read() as Int32); wramBank = Int(try r.read() as Int32)
        interruptFlag = try r.read(); interruptEnable = try r.read()
        doubleSpeed = try r.readBool(); speedArmed = try r.readBool()
        hdmaSource = try r.read(); hdmaDest = try r.read(); hdmaLength = Int(try r.read() as Int32); hdmaActive = try r.readBool()
        try timer.restore(r); try joypad.restore(r); try serial.restore(r); try ppu.restore(r); try apu.restore(r)
    }
}
