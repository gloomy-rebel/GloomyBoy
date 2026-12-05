/// Audio processing unit: four legacy PSG channels plus Direct Sound A/B, mixed at 32768 Hz.
public final class APU {
    public static let sampleRate = 32768
    static let cyclesPerSample: Int64 = 512
    static let cyclesPerSequencerStep: Int64 = 32768

    unowned(unsafe) let bus: Bus
    unowned(unsafe) let scheduler: Scheduler
    unowned(unsafe) var dma: DMAController!
    let output: AudioRingBuffer
    /// When true, samples are generated but not queued (fast-forward).
    var muted = false

    private var square1 = SquareChannel()
    private var square2 = SquareChannel()
    private var wave = WaveChannel()
    private var noise = NoiseChannel()
    private var fifo = [SoundFIFO(), SoundFIFO()]
    private var sequencerStep = 0
    private var masterEnable = false

    init(bus: Bus, scheduler: Scheduler, output: AudioRingBuffer) {
        self.bus = bus
        self.scheduler = scheduler
        self.output = output
    }

    func start() {
        scheduler.schedule(.apuSample, at: scheduler.now + APU.cyclesPerSample)
        scheduler.schedule(.apuSequencer, at: scheduler.now + APU.cyclesPerSequencerStep)
    }

    func reset() {
        square1 = SquareChannel(); square2 = SquareChannel(); wave = WaveChannel(); noise = NoiseChannel()
        fifo = [SoundFIFO(), SoundFIFO()]
        sequencerStep = 0
        masterEnable = false
    }

    // MARK: - Registers

    @inline(__always) private func reg(_ o: Int) -> UInt16 { bus.io16(o) }

    func read16(_ o: Int) -> UInt16 {
        switch o {
        case 0x60: return reg(o) & 0x007F
        case 0x62, 0x68: return reg(o) & 0xFFC0
        case 0x64, 0x6C, 0x74: return reg(o) & 0x4000
        case 0x70: return reg(o) & 0x00E0
        case 0x72: return reg(o) & 0xE000
        case 0x78: return reg(o) & 0xFF00
        case 0x7C: return reg(o) & 0x40FF
        case 0x80: return reg(o) & 0xFF77
        case 0x82: return reg(o) & 0x770F
        case 0x84:
            var v: UInt16 = masterEnable ? 0x80 : 0
            if square1.enabled { v |= 1 }
            if square2.enabled { v |= 2 }
            if wave.enabled { v |= 4 }
            if noise.enabled { v |= 8 }
            return v
        case 0x88: return reg(o)
        case 0x90..<0xA0:
            let bank = wave.bank ^ 1
            let i = bank * 16 + (o - 0x90)
            return UInt16(wave.ram[i]) | UInt16(wave.ram[i + 1]) << 8
        default: return 0
        }
    }

    func writeFIFO8(_ o: Int, _ v: UInt8) {
        fifo[o < 0xA4 ? 0 : 1].push(v)
    }

    func write16(_ o: Int, _ v: UInt16) {
        if o >= 0xA0 {
            let f = o < 0xA4 ? 0 : 1
            fifo[f].push(UInt8(truncatingIfNeeded: v))
            fifo[f].push(UInt8(truncatingIfNeeded: v >> 8))
            return
        }
        if o >= 0x90 {
            let bank = wave.bank ^ 1
            let i = bank * 16 + (o - 0x90)
            wave.ram[i] = UInt8(truncatingIfNeeded: v)
            wave.ram[i + 1] = UInt8(truncatingIfNeeded: v >> 8)
            return
        }
        // PSG registers are read-only while the sound circuit is off.
        if !masterEnable && o < 0x80 { return }

        switch o {
        case 0x60:
            bus.setIO16(o, v)
            square1.sweepShift = Int(v & 7)
            square1.sweepNegate = v & 8 != 0
            square1.sweepPeriod = Int((v >> 4) & 7)
        case 0x62, 0x68:
            bus.setIO16(o, v)
            writeSquareControl(o == 0x62 ? 1 : 2, v)
        case 0x64, 0x6C:
            bus.setIO16(o, v & 0x7FFF)
            if o == 0x64 { writeSquareFrequency(&square1, v) } else { writeSquareFrequency(&square2, v) }
        case 0x70:
            bus.setIO16(o, v)
            wave.twoBanks = v & 0x20 != 0
            wave.bank = Int((v >> 6) & 1)
            wave.dacEnabled = v & 0x80 != 0
            if !wave.dacEnabled { wave.enabled = false }
        case 0x72:
            bus.setIO16(o, v)
            wave.length = 256 - Int(v & 0xFF)
            wave.volumeCode = Int((v >> 13) & 3)
            wave.force75 = v & 0x8000 != 0
        case 0x74:
            bus.setIO16(o, v & 0x7FFF)
            wave.frequency = Int(v & 0x7FF)
            wave.lengthEnabled = v & 0x4000 != 0
            if v & 0x8000 != 0 { wave.trigger() }
        case 0x78:
            bus.setIO16(o, v)
            noise.length = 64 - Int(v & 0x3F)
            noise.envelope.write(v)
            if !noise.envelope.dacEnabled { noise.enabled = false }
        case 0x7C:
            bus.setIO16(o, v & 0x7FFF)
            noise.divisor = Int(v & 7)
            noise.narrow = v & 8 != 0
            noise.shift = Int((v >> 4) & 0xF)
            noise.lengthEnabled = v & 0x4000 != 0
            if v & 0x8000 != 0 { noise.trigger() }
        case 0x80:
            bus.setIO16(o, v)
        case 0x82:
            bus.setIO16(o, v & 0x770F)
            if v & 0x0800 != 0 { fifo[0].reset() }
            if v & 0x8000 != 0 { fifo[1].reset() }
        case 0x84:
            let enable = v & 0x80 != 0
            if masterEnable && !enable {
                square1 = SquareChannel(); square2 = SquareChannel(); noise = NoiseChannel()
                let ram = wave.ram
                wave = WaveChannel(); wave.ram = ram
                for r in stride(from: 0x60, to: 0x82, by: 2) { bus.setIO16(r, 0) }
            }
            masterEnable = enable
            bus.setIO16(o, v & 0x80)
        case 0x88:
            bus.setIO16(o, v & 0xC3FE)
        default:
            break
        }
    }

    private func writeSquareControl(_ channel: Int, _ v: UInt16) {
        if channel == 1 {
            square1.length = 64 - Int(v & 0x3F)
            square1.duty = Int((v >> 6) & 3)
            square1.envelope.write(v)
            if !square1.envelope.dacEnabled { square1.enabled = false }
        } else {
            square2.length = 64 - Int(v & 0x3F)
            square2.duty = Int((v >> 6) & 3)
            square2.envelope.write(v)
            if !square2.envelope.dacEnabled { square2.enabled = false }
        }
    }

    private func writeSquareFrequency(_ ch: inout SquareChannel, _ v: UInt16) {
        ch.frequency = Int(v & 0x7FF)
        ch.lengthEnabled = v & 0x4000 != 0
        if v & 0x8000 != 0 { ch.trigger() }
    }

    // MARK: - Direct Sound

    /// Timer 0 or 1 overflowed: each FIFO bound to it plays its next sample.
    func timerOverflow(_ timer: Int) {
        guard masterEnable else { return }
        let cnt = reg(0x82)
        for f in 0..<2 {
            let selected = Int((cnt >> (10 + UInt16(f) * 4)) & 1)
            guard selected == timer else { continue }
            fifo[f].pop()
            if fifo[f].count <= 16 { dma.fifoRequest(f) }
        }
    }

    // MARK: - Sample generation

    func sequencerEvent(at time: Int64) {
        scheduler.schedule(.apuSequencer, at: time + APU.cyclesPerSequencerStep)
        guard masterEnable else { return }
        switch sequencerStep {
        case 0, 4:
            clockLengths()
        case 2, 6:
            clockLengths()
            square1.clockSweep()
        case 7:
            square1.envelope.clock(); square2.envelope.clock(); noise.envelope.clock()
        default:
            break
        }
        sequencerStep = (sequencerStep + 1) & 7
    }

    private func clockLengths() {
        square1.clockLength(); square2.clockLength(); wave.clockLength(); noise.clockLength()
    }

    func sampleEvent(at time: Int64) {
        scheduler.schedule(.apuSample, at: time + APU.cyclesPerSample)
        let cycles = Int(APU.cyclesPerSample)
        var left = 0, right = 0
        if masterEnable {
            if square1.enabled { square1.advance(cycles) }
            if square2.enabled { square2.advance(cycles) }
            if wave.enabled { wave.advance(cycles) }
            if noise.enabled { noise.advance(cycles) }

            let cntL = Int(reg(0x80))
            let cntH = Int(reg(0x82))
            let outputs = [square1.output, square2.output, wave.output, noise.output]
            var psgL = 0, psgR = 0
            for c in 0..<4 {
                if cntL & (0x1000 << c) != 0 { psgL += outputs[c] }
                if cntL & (0x0100 << c) != 0 { psgR += outputs[c] }
            }
            psgL *= 1 + ((cntL >> 4) & 7)
            psgR *= 1 + (cntL & 7)
            let psgShift = [2, 1, 0, 2][cntH & 3]
            left = psgL >> psgShift
            right = psgR >> psgShift

            let a = Int(fifo[0].current) << (cntH & 0x4 != 0 ? 2 : 1)
            let b = Int(fifo[1].current) << (cntH & 0x8 != 0 ? 2 : 1)
            if cntH & 0x0100 != 0 { right += a }
            if cntH & 0x0200 != 0 { left += a }
            if cntH & 0x1000 != 0 { right += b }
            if cntH & 0x2000 != 0 { left += b }
        }
        guard !muted else { return }
        let l = Float(max(-512, min(511, left))) / 512
        let r = Float(max(-512, min(511, right))) / 512
        output.push(l, r)
    }

    // MARK: - Save state

    func save(_ w: StateWriter) {
        func env(_ e: Envelope) {
            w.write(Int32(e.initialVolume)); w.write(e.increase); w.write(Int32(e.period))
            w.write(Int32(e.volume)); w.write(Int32(e.timer))
        }
        for s in [square1, square2] {
            w.write(s.enabled); env(s.envelope); w.write(Int32(s.duty)); w.write(Int32(s.step))
            w.write(Int32(s.frequency)); w.write(Int32(s.timer)); w.write(Int32(s.length)); w.write(s.lengthEnabled)
            w.write(Int32(s.sweepPeriod)); w.write(s.sweepNegate); w.write(Int32(s.sweepShift))
            w.write(Int32(s.sweepTimer)); w.write(s.sweepEnabled); w.write(Int32(s.shadowFrequency))
        }
        w.write(wave.enabled); w.write(wave.dacEnabled); w.write(wave.twoBanks); w.write(Int32(wave.bank))
        w.write(Int32(wave.frequency)); w.write(Int32(wave.timer)); w.write(Int32(wave.position))
        w.write(Int32(wave.length)); w.write(wave.lengthEnabled); w.write(Int32(wave.volumeCode)); w.write(wave.force75)
        w.write(array: wave.ram)
        w.write(noise.enabled); env(noise.envelope); w.write(Int32(noise.divisor)); w.write(Int32(noise.shift))
        w.write(noise.narrow); w.write(noise.lfsr); w.write(Int32(noise.timer)); w.write(Int32(noise.length))
        w.write(noise.lengthEnabled)
        for f in fifo {
            w.write(array: f.buffer.map { UInt8(bitPattern: $0) })
            w.write(Int32(f.readPos)); w.write(Int32(f.writePos)); w.write(Int32(f.count)); w.write(f.current)
        }
        w.write(Int32(sequencerStep)); w.write(masterEnable)
    }

    func load(_ r: StateReader) throws {
        func i32() throws -> Int { Int(try r.read() as Int32) }
        func env() throws -> Envelope {
            var e = Envelope()
            e.initialVolume = try i32(); e.increase = try r.readBool(); e.period = try i32()
            e.volume = try i32(); e.timer = try i32()
            return e
        }
        func square() throws -> SquareChannel {
            var s = SquareChannel()
            s.enabled = try r.readBool(); s.envelope = try env(); s.duty = try i32(); s.step = try i32()
            s.frequency = try i32(); s.timer = try i32(); s.length = try i32(); s.lengthEnabled = try r.readBool()
            s.sweepPeriod = try i32(); s.sweepNegate = try r.readBool(); s.sweepShift = try i32()
            s.sweepTimer = try i32(); s.sweepEnabled = try r.readBool(); s.shadowFrequency = try i32()
            return s
        }
        square1 = try square()
        square2 = try square()
        wave.enabled = try r.readBool(); wave.dacEnabled = try r.readBool(); wave.twoBanks = try r.readBool()
        wave.bank = try i32(); wave.frequency = try i32(); wave.timer = try i32(); wave.position = try i32()
        wave.length = try i32(); wave.lengthEnabled = try r.readBool(); wave.volumeCode = try i32()
        wave.force75 = try r.readBool(); wave.ram = try r.readArray()
        noise.enabled = try r.readBool(); noise.envelope = try env(); noise.divisor = try i32(); noise.shift = try i32()
        noise.narrow = try r.readBool(); noise.lfsr = try r.read(); noise.timer = try i32(); noise.length = try i32()
        noise.lengthEnabled = try r.readBool()
        for f in 0..<2 {
            fifo[f].buffer = try r.readArray().map { Int8(bitPattern: $0) }
            fifo[f].readPos = try i32(); fifo[f].writePos = try i32(); fifo[f].count = try i32()
            fifo[f].current = try r.read()
        }
        sequencerStep = try i32(); masterEnable = try r.readBool()
    }
}
