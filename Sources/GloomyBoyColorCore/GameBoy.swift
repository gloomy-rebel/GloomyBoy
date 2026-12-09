import GloomyBoyCore

/// A complete Game Boy or Game Boy Color. Drive it with `runFrame()` from one thread.
public final class GameBoy {
    public static let screenWidth = 160
    public static let screenHeight = 144
    /// CPU clock cycles in normal speed: 4.194304 MHz.
    public static let cyclesPerSecond = 4_194_304
    public static let framesPerSecond = Double(cyclesPerSecond) / Double(GBPPU.dotsPerFrame)

    public let cartridge: GBCartridge
    public let audio: AudioRingBuffer
    public private(set) var frameCount = 0

    let bus: GBBus
    let cpu: SM83

    public init(cartridge: GBCartridge, audio: AudioRingBuffer = AudioRingBuffer()) {
        self.cartridge = cartridge
        self.audio = audio
        bus = GBBus(cart: cartridge, audio: audio)
        cpu = SM83(bus: bus)
        reset()
    }

    /// True when the game has Color features and the console runs in Color mode.
    public var isColor: Bool { bus.isColor }

    /// Power-cycles the console. Save RAM is kept.
    public func reset() {
        bus.reset()
        cpu.reset(color: bus.isColor)
        frameCount = 0
    }

    /// Runs until the next frame is complete.
    public func runFrame() {
        bus.ppu.frameReady = false
        while !bus.ppu.frameReady {
            bus.tick(cpu.step())
            if bus.extraCycles > 0 {
                let stalled = bus.extraCycles
                bus.extraCycles = 0
                bus.tick(stalled)
            }
        }
        frameCount += 1
        for code in cheats { bus.poke(code) }
    }

    /// The last frame: 160x144 BGRA pixels.
    public var framebuffer: UnsafePointer<UInt32> { UnsafePointer(bus.ppu.framebuffer) }

    public func setButtons(_ buttons: GBButtons) { bus.joypad.set(buttons) }

    /// When true, audio is not queued (for fast-forward).
    public var audioMuted: Bool {
        get { bus.apu.muted }
        set { bus.apu.muted = newValue }
    }

    /// Bytes the game has sent over the serial port, which test ROMs use to report results.
    public var serialOutput: [UInt8] { bus.serial.output }

    /// Active GameShark codes, applied once per frame. Not part of save states.
    public var cheats: [GameSharkCode] = []

    /// Reads a byte for debugging tools.
    public func peek(_ address: UInt16) -> UInt8 { bus.read(address) }

    /// CPU registers for debugging: AF, BC, DE, HL, SP, PC.
    public var registers: [UInt16] { [cpu.af, cpu.bc, cpu.de, cpu.hl, cpu.sp, cpu.pc] }

    // MARK: - Save states

    private static let stateMagic: UInt32 = 0x5453_4247 // "GBST"
    public static let stateVersion: UInt32 = 1

    public func saveState() -> [UInt8] {
        let w = StateWriter()
        w.write(GameBoy.stateMagic)
        w.write(GameBoy.stateVersion)
        w.write(cartridge.checksum)
        w.write(Int64(frameCount))
        cpu.save(w)
        bus.save(w)
        cartridge.save(w)
        return w.data
    }

    public func loadState(_ data: [UInt8]) throws {
        let r = StateReader(data)
        guard try r.read() as UInt32 == GameBoy.stateMagic else { throw SaveStateError.badMagic }
        let version: UInt32 = try r.read()
        guard version == GameBoy.stateVersion else { throw SaveStateError.unsupportedVersion(version) }
        guard try r.read() as UInt32 == cartridge.checksum else { throw SaveStateError.wrongGame }
        let frames = Int(try r.read() as Int64)
        try cpu.restore(r)
        try bus.restore(r)
        try cartridge.restore(r)
        frameCount = frames
    }
}
