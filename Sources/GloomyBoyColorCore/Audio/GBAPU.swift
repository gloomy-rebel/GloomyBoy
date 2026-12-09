import GloomyBoyCore

/// The sound unit: two pulse channels (the first with a frequency sweep), a wave channel and a
/// noise channel. Mixed to stereo at 32768 Hz, which is exactly the CPU clock divided by 128.
final class GBAPU {
    static let sampleRate = 32768
    private static let dotsPerSample = 128
    private static let dotsPerSequencerStep = 8192

    private let output: AudioRingBuffer
    /// When true, no audio is queued (for fast-forward).
    var muted = false

    private struct Pulse {
        var enabled = false
        var duty = 0, length = 0, lengthEnable = false
        var volume = 0, envelopeAdd = false, envelopePeriod = 0, envelopeTimer = 0, initialVolume = 0
        var frequency = 0, timer = 0, position = 0
        // Sweep (channel 1 only)
        var sweepPeriod = 0, sweepDown = false, sweepShift = 0, sweepTimer = 0, sweepEnabled = false, shadow = 0
        var nr0: UInt8 = 0, nr1: UInt8 = 0, nr2: UInt8 = 0, nr3: UInt8 = 0, nr4: UInt8 = 0
        var dacOn: Bool { nr2 & 0xF8 != 0 }
    }

    private var ch1 = Pulse(), ch2 = Pulse()

    // Wave channel
    private var waveEnabled = false, waveDAC = false, waveLengthEnable = false
    private var waveLength = 0, waveLevel = 0, waveFrequency = 0, waveTimer = 0, wavePosition = 0
    private var nr30: UInt8 = 0, nr31: UInt8 = 0, nr32: UInt8 = 0, nr33: UInt8 = 0, nr34: UInt8 = 0
    private var waveRAM = [UInt8](repeating: 0, count: 16)

    // Noise channel
    private var noiseEnabled = false, noiseLengthEnable = false
    private var noiseLength = 0, noiseVolume = 0, noiseEnvelopeAdd = false, noiseEnvelopePeriod = 0
    private var noiseEnvelopeTimer = 0, noiseInitialVolume = 0
    private var noiseTimer = 0, lfsr = 0x7FFF
    private var nr41: UInt8 = 0, nr42: UInt8 = 0, nr43: UInt8 = 0, nr44: UInt8 = 0

    private var nr50: UInt8 = 0, nr51: UInt8 = 0
    private var powered = true
    private var sequencerStep = 0
    private var sequencerDots = 0
    private var sampleDots = 0
    private var accumulatedLeft: Float = 0, accumulatedRight: Float = 0
    private var filterLeft: Float = 0, filterRight: Float = 0

    private static let duties: [[Int]] = [
        [0, 0, 0, 0, 0, 0, 0, 1], [1, 0, 0, 0, 0, 0, 0, 1], [1, 0, 0, 0, 0, 1, 1, 1], [0, 1, 1, 1, 1, 1, 1, 0],
    ]
    private static let noiseDivisors = [8, 16, 32, 48, 64, 80, 96, 112]

    init(output: AudioRingBuffer) {
        self.output = output
        reset()
    }

    func reset() {
        ch1 = Pulse(); ch2 = Pulse()
        waveEnabled = false; waveDAC = false; waveLengthEnable = false; waveLength = 0
        waveLevel = 0; waveFrequency = 0; waveTimer = 0; wavePosition = 0
        nr30 = 0; nr31 = 0; nr32 = 0; nr33 = 0; nr34 = 0
        noiseEnabled = false; noiseLengthEnable = false; noiseLength = 0; noiseVolume = 0
        noiseTimer = 0; lfsr = 0x7FFF
        nr41 = 0; nr42 = 0; nr43 = 0; nr44 = 0
        nr50 = 0x77; nr51 = 0xF3; powered = true
        // The boot ROM plays the start-up chime and leaves these registers set.
        ch1.nr1 = 0xBF; ch1.nr2 = 0xF3; ch1.nr4 = 0xBF; ch1.duty = 2
        ch2.nr1 = 0x3F
        sequencerStep = 0; sequencerDots = 0; sampleDots = 0
        accumulatedLeft = 0; accumulatedRight = 0; filterLeft = 0; filterRight = 0
    }

    // MARK: - Registers

    func read(_ address: UInt16) -> UInt8 {
        switch address {
        case 0xFF10: return ch1.nr0 | 0x80
        case 0xFF11: return ch1.nr1 | 0x3F
        case 0xFF12: return ch1.nr2
        case 0xFF13: return 0xFF
        case 0xFF14: return ch1.nr4 | 0xBF
        case 0xFF16: return ch2.nr1 | 0x3F
        case 0xFF17: return ch2.nr2
        case 0xFF19: return ch2.nr4 | 0xBF
        case 0xFF1A: return nr30 | 0x7F
        case 0xFF1C: return nr32 | 0x9F
        case 0xFF1E: return nr34 | 0xBF
        case 0xFF21: return nr42
        case 0xFF22: return nr43
        case 0xFF23: return nr44 | 0xBF
        case 0xFF24: return nr50
        case 0xFF25: return nr51
        case 0xFF26:
            var status: UInt8 = powered ? 0x80 : 0
            if ch1.enabled { status |= 1 }
            if ch2.enabled { status |= 2 }
            if waveEnabled { status |= 4 }
            if noiseEnabled { status |= 8 }
            return status | 0x70
        case 0xFF30...0xFF3F:
            return waveEnabled ? waveRAM[wavePosition / 2] : waveRAM[Int(address - 0xFF30)]
        default: return 0xFF
        }
    }

    func write(_ address: UInt16, _ value: UInt8) {
        if address >= 0xFF30 && address <= 0xFF3F {
            waveRAM[waveEnabled ? wavePosition / 2 : Int(address - 0xFF30)] = value
            return
        }
        if address == 0xFF26 {
            let on = value & 0x80 != 0
            if powered && !on { powerOff() }
            powered = on
            return
        }
        guard powered else { return }
        switch address {
        case 0xFF10: ch1.nr0 = value; ch1.sweepPeriod = Int(value >> 4 & 7); ch1.sweepDown = value & 8 != 0; ch1.sweepShift = Int(value & 7)
        case 0xFF11: writeLength(&ch1, value)
        case 0xFF12: ch1.nr2 = value; if !ch1.dacOn { ch1.enabled = false }
        case 0xFF13: ch1.nr3 = value; ch1.frequency = ch1.frequency & 0x700 | Int(value)
        case 0xFF14: writeControl(&ch1, value, hasSweep: true)
        case 0xFF16: writeLength(&ch2, value)
        case 0xFF17: ch2.nr2 = value; if !ch2.dacOn { ch2.enabled = false }
        case 0xFF18: ch2.nr3 = value; ch2.frequency = ch2.frequency & 0x700 | Int(value)
        case 0xFF19: writeControl(&ch2, value, hasSweep: false)
        case 0xFF1A:
            nr30 = value; waveDAC = value & 0x80 != 0
            if !waveDAC { waveEnabled = false }
        case 0xFF1B: nr31 = value; waveLength = 256 - Int(value)
        case 0xFF1C: nr32 = value; waveLevel = Int(value >> 5 & 3)
        case 0xFF1D: nr33 = value; waveFrequency = waveFrequency & 0x700 | Int(value)
        case 0xFF1E:
            nr34 = value; waveFrequency = waveFrequency & 0xFF | Int(value & 7) << 8
            waveLengthEnable = value & 0x40 != 0
            if value & 0x80 != 0 { triggerWave() }
        case 0xFF20: nr41 = value; noiseLength = 64 - Int(value & 0x3F)
        case 0xFF21:
            nr42 = value; noiseInitialVolume = Int(value >> 4); noiseEnvelopeAdd = value & 8 != 0
            noiseEnvelopePeriod = Int(value & 7)
            if value & 0xF8 == 0 { noiseEnabled = false }
        case 0xFF22: nr43 = value
        case 0xFF23:
            nr44 = value; noiseLengthEnable = value & 0x40 != 0
            if value & 0x80 != 0 { triggerNoise() }
        case 0xFF24: nr50 = value
        case 0xFF25: nr51 = value
        default: break
        }
    }

    private func powerOff() {
        let wave = waveRAM
        reset()
        waveRAM = wave
        ch1 = Pulse(); ch2 = Pulse(); nr50 = 0; nr51 = 0
        powered = false
    }

    private func writeLength(_ ch: inout Pulse, _ value: UInt8) {
        ch.nr1 = value; ch.duty = Int(value >> 6); ch.length = 64 - Int(value & 0x3F)
    }

    private func writeControl(_ ch: inout Pulse, _ value: UInt8, hasSweep: Bool) {
        ch.nr4 = value
        ch.frequency = ch.frequency & 0xFF | Int(value & 7) << 8
        ch.lengthEnable = value & 0x40 != 0
        if value & 0x80 != 0 { trigger(&ch, hasSweep: hasSweep) }
    }

    private func trigger(_ ch: inout Pulse, hasSweep: Bool) {
        ch.enabled = ch.dacOn
        if ch.length == 0 { ch.length = 64 }
        ch.timer = (2048 - ch.frequency) * 4
        ch.initialVolume = Int(ch.nr2 >> 4); ch.volume = ch.initialVolume
        ch.envelopeAdd = ch.nr2 & 8 != 0; ch.envelopePeriod = Int(ch.nr2 & 7)
        ch.envelopeTimer = ch.envelopePeriod == 0 ? 8 : ch.envelopePeriod
        if hasSweep {
            ch.shadow = ch.frequency
            ch.sweepTimer = ch.sweepPeriod == 0 ? 8 : ch.sweepPeriod
            ch.sweepEnabled = ch.sweepPeriod != 0 || ch.sweepShift != 0
            if ch.sweepShift != 0 && sweepTarget(ch) > 2047 { ch.enabled = false }
        }
    }

    private func sweepTarget(_ ch: Pulse) -> Int {
        let delta = ch.shadow >> ch.sweepShift
        return ch.sweepDown ? ch.shadow - delta : ch.shadow + delta
    }

    private func triggerWave() {
        waveEnabled = waveDAC
        if waveLength == 0 { waveLength = 256 }
        waveTimer = (2048 - waveFrequency) * 2
        wavePosition = 0
    }

    private func triggerNoise() {
        noiseEnabled = nr42 & 0xF8 != 0
        if noiseLength == 0 { noiseLength = 64 }
        noiseTimer = GBAPU.noiseDivisors[Int(nr43 & 7)] << Int(nr43 >> 4)
        noiseVolume = noiseInitialVolume
        noiseEnvelopeTimer = noiseEnvelopePeriod == 0 ? 8 : noiseEnvelopePeriod
        lfsr = 0x7FFF
    }

    // MARK: - Running

    func advance(_ dots: Int) {
        guard powered else {
            sampleDots += dots
            while sampleDots >= GBAPU.dotsPerSample { sampleDots -= GBAPU.dotsPerSample; push(0, 0) }
            return
        }
        var left = dots
        while left > 0 {
            let step = min(left, GBAPU.dotsPerSample - sampleDots, GBAPU.dotsPerSequencerStep - sequencerDots)
            runChannels(step)
            let (l, r) = mix()
            accumulatedLeft += l * Float(step)
            accumulatedRight += r * Float(step)
            sampleDots += step
            sequencerDots += step
            left -= step
            if sequencerDots == GBAPU.dotsPerSequencerStep { sequencerDots = 0; stepSequencer() }
            if sampleDots == GBAPU.dotsPerSample {
                sampleDots = 0
                push(accumulatedLeft / Float(GBAPU.dotsPerSample), accumulatedRight / Float(GBAPU.dotsPerSample))
                accumulatedLeft = 0; accumulatedRight = 0
            }
        }
    }

    private func push(_ left: Float, _ right: Float) {
        // A high-pass filter removes the DC offset, like the capacitor on real hardware.
        let l = left - filterLeft, r = right - filterRight
        filterLeft = left - l * 0.9946
        filterRight = right - r * 0.9946
        guard !muted else { return }
        output.push(l, r)
    }

    private func runChannels(_ dots: Int) {
        run(&ch1, dots, period: 4)
        run(&ch2, dots, period: 4)
        if waveEnabled {
            waveTimer -= dots
            while waveTimer <= 0 {
                waveTimer += (2048 - waveFrequency) * 2
                wavePosition = (wavePosition + 1) & 31
            }
        }
        if noiseEnabled {
            noiseTimer -= dots
            while noiseTimer <= 0 {
                noiseTimer += max(1, GBAPU.noiseDivisors[Int(nr43 & 7)] << Int(nr43 >> 4))
                let bit = (lfsr ^ lfsr >> 1) & 1
                lfsr = lfsr >> 1 | bit << 14
                if nr43 & 8 != 0 { lfsr = lfsr & ~0x40 | bit << 6 }
            }
        }
    }

    private func run(_ ch: inout Pulse, _ dots: Int, period: Int) {
        guard ch.enabled else { return }
        ch.timer -= dots
        while ch.timer <= 0 {
            ch.timer += (2048 - ch.frequency) * period
            ch.position = (ch.position + 1) & 7
        }
    }

    private func stepSequencer() {
        if sequencerStep & 1 == 0 { clockLength() }
        if sequencerStep == 2 || sequencerStep == 6 { clockSweep() }
        if sequencerStep == 7 { clockEnvelopes() }
        sequencerStep = (sequencerStep + 1) & 7
    }

    private func clockLength() {
        for i in 0..<2 {
            if i == 0 { tickLength(&ch1) } else { tickLength(&ch2) }
        }
        if waveLengthEnable && waveLength > 0 {
            waveLength -= 1
            if waveLength == 0 { waveEnabled = false }
        }
        if noiseLengthEnable && noiseLength > 0 {
            noiseLength -= 1
            if noiseLength == 0 { noiseEnabled = false }
        }
    }

    private func tickLength(_ ch: inout Pulse) {
        guard ch.lengthEnable && ch.length > 0 else { return }
        ch.length -= 1
        if ch.length == 0 { ch.enabled = false }
    }

    private func clockSweep() {
        guard ch1.sweepEnabled, ch1.enabled else { return }
        ch1.sweepTimer -= 1
        guard ch1.sweepTimer <= 0 else { return }
        ch1.sweepTimer = ch1.sweepPeriod == 0 ? 8 : ch1.sweepPeriod
        guard ch1.sweepPeriod != 0 else { return }
        let target = sweepTarget(ch1)
        if target > 2047 {
            ch1.enabled = false
        } else if ch1.sweepShift != 0 {
            ch1.shadow = target
            ch1.frequency = target
            if sweepTarget(ch1) > 2047 { ch1.enabled = false }
        }
    }

    private func clockEnvelopes() {
        envelope(&ch1)
        envelope(&ch2)
        guard noiseEnvelopePeriod != 0 else { return }
        noiseEnvelopeTimer -= 1
        if noiseEnvelopeTimer <= 0 {
            noiseEnvelopeTimer = noiseEnvelopePeriod
            if noiseEnvelopeAdd && noiseVolume < 15 { noiseVolume += 1 }
            else if !noiseEnvelopeAdd && noiseVolume > 0 { noiseVolume -= 1 }
        }
    }

    private func envelope(_ ch: inout Pulse) {
        guard ch.envelopePeriod != 0 else { return }
        ch.envelopeTimer -= 1
        if ch.envelopeTimer <= 0 {
            ch.envelopeTimer = ch.envelopePeriod
            if ch.envelopeAdd && ch.volume < 15 { ch.volume += 1 }
            else if !ch.envelopeAdd && ch.volume > 0 { ch.volume -= 1 }
        }
    }

    // MARK: - Mixing

    /// Channel outputs in -1...1, or 0 when a channel is off or its DAC is.
    private func outputs() -> (Float, Float, Float, Float) {
        func dac(_ level: Int) -> Float { Float(level) / 7.5 - 1 }
        var o1: Float = 0, o2: Float = 0, o3: Float = 0, o4: Float = 0
        if ch1.enabled && ch1.dacOn { o1 = dac(GBAPU.duties[ch1.duty][ch1.position] * ch1.volume) }
        else if ch1.dacOn { o1 = dac(0) }
        if ch2.enabled && ch2.dacOn { o2 = dac(GBAPU.duties[ch2.duty][ch2.position] * ch2.volume) }
        else if ch2.dacOn { o2 = dac(0) }
        if waveDAC {
            if waveEnabled {
                let byte = waveRAM[wavePosition / 2]
                let sample = Int(wavePosition & 1 == 0 ? byte >> 4 : byte & 0xF)
                o3 = dac(waveLevel == 0 ? 0 : sample >> (waveLevel - 1))
            } else { o3 = dac(0) }
        }
        if noiseEnabled { o4 = dac(lfsr & 1 == 0 ? noiseVolume : 0) }
        else if nr42 & 0xF8 != 0 { o4 = dac(0) }
        return (o1, o2, o3, o4)
    }

    private func mix() -> (Float, Float) {
        let (o1, o2, o3, o4) = outputs()
        var left: Float = 0, right: Float = 0
        if nr51 & 0x10 != 0 { left += o1 }; if nr51 & 0x20 != 0 { left += o2 }
        if nr51 & 0x40 != 0 { left += o3 }; if nr51 & 0x80 != 0 { left += o4 }
        if nr51 & 0x01 != 0 { right += o1 }; if nr51 & 0x02 != 0 { right += o2 }
        if nr51 & 0x04 != 0 { right += o3 }; if nr51 & 0x08 != 0 { right += o4 }
        let leftVolume = Float(nr50 >> 4 & 7) + 1, rightVolume = Float(nr50 & 7) + 1
        return (left / 4 * leftVolume / 8 * 0.6, right / 4 * rightVolume / 8 * 0.6)
    }

    // MARK: - Save states

    func save(_ w: StateWriter) {
        for ch in [ch1, ch2] {
            for v in [ch.enabled, ch.lengthEnable, ch.envelopeAdd, ch.sweepDown, ch.sweepEnabled] { w.write(v) }
            for v in [ch.duty, ch.length, ch.volume, ch.envelopePeriod, ch.envelopeTimer, ch.initialVolume, ch.frequency,
                      ch.timer, ch.position, ch.sweepPeriod, ch.sweepShift, ch.sweepTimer, ch.shadow] { w.write(Int32(v)) }
            for v in [ch.nr0, ch.nr1, ch.nr2, ch.nr3, ch.nr4] { w.write(v) }
        }
        for v in [waveEnabled, waveDAC, waveLengthEnable, noiseEnabled, noiseLengthEnable, noiseEnvelopeAdd, powered] { w.write(v) }
        for v in [waveLength, waveLevel, waveFrequency, waveTimer, wavePosition, noiseLength, noiseVolume, noiseEnvelopePeriod,
                  noiseEnvelopeTimer, noiseInitialVolume, noiseTimer, lfsr, sequencerStep, sequencerDots, sampleDots] { w.write(Int32(v)) }
        for v in [nr30, nr31, nr32, nr33, nr34, nr41, nr42, nr43, nr44, nr50, nr51] { w.write(v) }
        w.write(array: waveRAM)
    }

    func restore(_ r: StateReader) throws {
        func pulse() throws -> Pulse {
            var ch = Pulse()
            ch.enabled = try r.readBool(); ch.lengthEnable = try r.readBool(); ch.envelopeAdd = try r.readBool()
            ch.sweepDown = try r.readBool(); ch.sweepEnabled = try r.readBool()
            func int() throws -> Int { Int(try r.read() as Int32) }
            ch.duty = try int(); ch.length = try int(); ch.volume = try int(); ch.envelopePeriod = try int()
            ch.envelopeTimer = try int(); ch.initialVolume = try int(); ch.frequency = try int(); ch.timer = try int()
            ch.position = try int(); ch.sweepPeriod = try int(); ch.sweepShift = try int(); ch.sweepTimer = try int()
            ch.shadow = try int()
            ch.nr0 = try r.read(); ch.nr1 = try r.read(); ch.nr2 = try r.read(); ch.nr3 = try r.read(); ch.nr4 = try r.read()
            return ch
        }
        ch1 = try pulse(); ch2 = try pulse()
        waveEnabled = try r.readBool(); waveDAC = try r.readBool(); waveLengthEnable = try r.readBool()
        noiseEnabled = try r.readBool(); noiseLengthEnable = try r.readBool(); noiseEnvelopeAdd = try r.readBool()
        powered = try r.readBool()
        func int() throws -> Int { Int(try r.read() as Int32) }
        waveLength = try int(); waveLevel = try int(); waveFrequency = try int(); waveTimer = try int()
        wavePosition = try int(); noiseLength = try int(); noiseVolume = try int(); noiseEnvelopePeriod = try int()
        noiseEnvelopeTimer = try int(); noiseInitialVolume = try int(); noiseTimer = try int(); lfsr = try int()
        sequencerStep = try int(); sequencerDots = try int(); sampleDots = try int()
        nr30 = try r.read(); nr31 = try r.read(); nr32 = try r.read(); nr33 = try r.read(); nr34 = try r.read()
        nr41 = try r.read(); nr42 = try r.read(); nr43 = try r.read(); nr44 = try r.read()
        nr50 = try r.read(); nr51 = try r.read()
        let wave = try r.readArray()
        guard wave.count == 16 else { throw SaveStateError.truncated }
        waveRAM = wave
        accumulatedLeft = 0; accumulatedRight = 0
    }
}
