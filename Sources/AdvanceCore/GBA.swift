/// A complete Game Boy Advance. Drive it with `runFrame()` from one thread.
public final class GBA {
    public static let cyclesPerSecond = 16_777_216
    public static let cyclesPerFrame = 280_896
    public static let framesPerSecond = Double(cyclesPerSecond) / Double(cyclesPerFrame)

    public let cartridge: Cartridge
    public let audio: AudioRingBuffer
    /// True when running a real BIOS dump instead of the built-in replacement.
    public let usesBIOSImage: Bool
    public let skipsBootLogo: Bool
    public private(set) var frameCount: Int = 0

    let scheduler = Scheduler()
    let irq = InterruptController()
    let bus: Bus
    let cpu: CPU
    let ppu: PPU
    let apu: APU
    let dma: DMAController
    let timers: Timers
    let keypad: Keypad
    let hle: HLEBios?

    /// - Parameters:
    ///   - bios: a 16 KB BIOS dump, or nil for the built-in BIOS.
    ///   - skipBootLogo: with a BIOS dump, start the game directly instead of running the intro.
    public init(cartridge: Cartridge, bios: [UInt8]? = nil, skipBootLogo: Bool = true,
                audio: AudioRingBuffer = AudioRingBuffer()) throws {
        self.cartridge = cartridge
        self.audio = audio
        if let bios { try BIOSImage.validate(bios) }
        usesBIOSImage = bios != nil
        skipsBootLogo = bios == nil || skipBootLogo

        bus = Bus(scheduler: scheduler, irq: irq)
        cpu = CPU(bus: bus, scheduler: scheduler)
        ppu = PPU(bus: bus, scheduler: scheduler, irq: irq)
        apu = APU(bus: bus, scheduler: scheduler, output: audio)
        dma = DMAController(bus: bus, irq: irq, scheduler: scheduler)
        timers = Timers(scheduler: scheduler, irq: irq, bus: bus)
        keypad = Keypad(irq: irq)
        hle = bios == nil ? HLEBios(bus: bus, irq: irq, scheduler: scheduler) : nil

        bus.attach(cart: cartridge)
        bus.ppu = ppu; bus.apu = apu; bus.dma = dma; bus.timers = timers; bus.keypad = keypad
        ppu.dma = dma
        apu.dma = dma
        timers.apu = apu
        cpu.hle = hle
        hle?.cpu = cpu
        hle?.runGuest = { [unowned self] address, budget in self.runNested(until: address, budget: budget) }

        let image = bios ?? HLEBios.stubImage()
        image.withUnsafeBytes { bus.bios.copyMemory(from: $0.baseAddress!, byteCount: BIOSImage.size) }
        reset()
    }

    /// Power-cycles the console. Save memory is kept.
    public func reset() {
        scheduler.reset()
        bus.resetMemory()
        irq.reset()
        dma.reset()
        timers.reset()
        apu.reset()
        cpu.reset()
        keypad.set([])
        bus.biosLatch = 0xE129_F000
        bus.executingBIOS = false
        frameCount = 0

        if skipsBootLogo {
            let boot = hle ?? HLEBios(bus: bus, irq: irq, scheduler: scheduler)
            boot.setPostBootRegisters(cpu)
            ppu.write16(0x00, 0x0080)
            for o in [0x20, 0x26, 0x30, 0x36] { ppu.write16(o, 0x100) }
            bus.setIO16(0x88, 0x0200)
            bus.io.storeBytes(of: UInt8(1), toByteOffset: 0x300, as: UInt8.self)
            cpu.jump(to: 0x0800_0000, thumb: false)
        } else {
            cpu.setCPSR(0xD3)
            cpu.jump(to: 0, thumb: false)
            bus.executingBIOS = true
        }
        ppu.start()
        apu.start()
    }

    /// Runs until the start of the next vertical blank (one video frame).
    public func runFrame() {
        ppu.frameReady = false
        if !cheats.isEmpty {
            let pressed = ~keypad.keyinput & 0x03FF
            for cheat in cheats { cheat.apply(bus, pressed: pressed) }
        }
        let cpu = self.cpu, irq = self.irq, scheduler = self.scheduler
        while !ppu.frameReady {
            if irq.halted {
                scheduler.skipToNextEvent()
            } else {
                while scheduler.now < scheduler.nextTime {
                    if irq.irqLine && !cpu.irqDisabled { cpu.serviceIRQ() }
                    cpu.step()
                    if irq.halted { break }
                }
            }
            dispatchDueEvents()
        }
        frameCount += 1
    }

    private func dispatchDueEvents() {
        while let (kind, time) = scheduler.popDue() {
            switch kind {
            case .ppu: ppu.event(at: time)
            case .timer0: timers.overflowEvent(0, at: time)
            case .timer1: timers.overflowEvent(1, at: time)
            case .timer2: timers.overflowEvent(2, at: time)
            case .timer3: timers.overflowEvent(3, at: time)
            case .apuSample: apu.sampleEvent(at: time)
            case .apuSequencer: apu.sequencerEvent(at: time)
            }
        }
    }

    /// Runs game code from inside a high-level BIOS call until it reaches `address` in ARM
    /// state, for at most `budget` instructions. Events and interrupts are handled as in
    /// `runFrame`; a frame that completes meanwhile is still reported by `runFrame`.
    private func runNested(until address: UInt32, budget: Int) -> Bool {
        var remaining = budget
        while !(cpu.currentInstructionAddress == address && !cpu.thumb) {
            guard remaining > 0 else { return false }
            remaining -= 1
            if irq.halted {
                scheduler.skipToNextEvent()
            } else {
                if irq.irqLine && !cpu.irqDisabled { cpu.serviceIRQ() }
                cpu.step()
            }
            if scheduler.now >= scheduler.nextTime { dispatchDueEvents() }
        }
        return true
    }

    /// The last completed frame: 240x160 BGRA pixels.
    public var framebuffer: UnsafePointer<UInt32> { UnsafePointer(ppu.framebuffer) }

    public func setButtons(_ buttons: GBAButtons) { keypad.set(buttons) }

    /// CPU state for debugging: r0-r15 (r15 = next instruction), CPSR, and whether the CPU is halted.
    /// Reads a halfword without timing side effects, for debugging tools.
    public func peek16(_ address: UInt32) -> UInt16 { bus.load16(address) }

    public var debugState: (registers: [UInt32], cpsr: UInt32, halted: Bool) {
        var regs = (0..<16).map { cpu.r[$0] }
        regs[15] = cpu.currentInstructionAddress
        return (regs, cpu.cpsr, irq.halted)
    }

    /// Reads a halfword without timing or side effects on the CPU, for debugging tools
    /// (I/O registers, palette, VRAM, OAM, RAM).
    public func debugRead16(_ address: UInt32) -> UInt16 {
        // I/O: the raw last-written value, including write-only registers.
        if address >> 24 == 0x04 && address & 0xFFFFFF < 0x400 { return bus.io16(Int(address & 0x3FE)) }
        return bus.load16(address & ~1)
    }

    /// Layers to hide when rendering, for debugging: 0-3 for BG0-BG3, 4 for sprites.
    /// Active cheats. Their memory writes happen at the start of every frame (the start of
    /// VBlank); ROM patches stay in place until the cheat is removed. Not part of save states.
    public var cheats: [CheatCode] = [] {
        didSet {
            cartridge.restoreROMPatches()
            for patch in cheats.flatMap(\.romPatches) { cartridge.patchROM16(patch.address, patch.value) }
        }
    }

    public var hiddenLayers: Set<Int> = [] {
        didSet { ppu.debugLayerMask = ~hiddenLayers.reduce(UInt16(0)) { $0 | 0x100 << UInt16($1) } }
    }

    /// When true, audio is not queued (for fast-forward).
    public var audioMuted: Bool {
        get { apu.muted }
        set { apu.muted = newValue }
    }

    // MARK: - Save states

    private static let stateMagic: UInt32 = 0x5644_4153 // "SADV"
    public static let stateVersion: UInt32 = 3

    public func saveState() -> [UInt8] {
        let w = StateWriter()
        w.write(GBA.stateMagic)
        w.write(GBA.stateVersion)
        w.write(cartridge.checksum)
        w.write(Int64(frameCount))
        scheduler.save(w)
        cpu.save(w)
        bus.save(w)
        irq.save(w)
        keypad.save(w)
        ppu.save(w)
        apu.save(w)
        dma.save(w)
        timers.save(w)
        w.write(cartridge.backup != nil)
        cartridge.backup?.saveState(w)
        w.write(hle != nil)
        hle?.save(w)
        w.write(cartridge.gpio != nil)
        cartridge.gpio?.save(w)
        return w.data
    }

    public func loadState(_ data: [UInt8]) throws {
        let r = StateReader(data)
        guard (try? r.read() as UInt32) == GBA.stateMagic else { throw SaveStateError.badMagic }
        let version: UInt32 = try r.read()
        guard version == GBA.stateVersion else { throw SaveStateError.unsupportedVersion(version) }
        guard (try r.read() as UInt32) == cartridge.checksum else { throw SaveStateError.wrongGame }

        let backup = saveState()
        do {
            try restore(r)
        } catch {
            try? restore(StateReader(backup), skipHeader: true)
            throw error
        }
    }

    private func restore(_ r: StateReader, skipHeader: Bool = false) throws {
        if skipHeader {
            let _: UInt32 = try r.read(); let _: UInt32 = try r.read(); let _: UInt32 = try r.read()
        }
        frameCount = Int(try r.read() as Int64)
        try scheduler.load(r)
        try cpu.load(r)
        try bus.load(r)
        try irq.load(r)
        try keypad.load(r)
        try ppu.load(r)
        try apu.load(r)
        try dma.load(r)
        try timers.load(r)
        if try r.readBool() { try cartridge.backup?.loadState(r) }
        if try r.readBool() { try hle?.load(r) }
        if try r.readBool() { try cartridge.gpio?.load(r) }
    }
}
