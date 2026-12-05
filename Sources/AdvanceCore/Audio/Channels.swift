/// Volume envelope shared by the square and noise channels.
struct Envelope {
    var initialVolume = 0
    var increase = false
    var period = 0
    var volume = 0
    var timer = 0

    /// From the high byte of the envelope register.
    mutating func write(_ v: UInt16) {
        initialVolume = Int(v >> 12)
        increase = v & 0x0800 != 0
        period = Int((v >> 8) & 7)
    }

    var dacEnabled: Bool { initialVolume != 0 || increase }

    mutating func trigger() { volume = initialVolume; timer = period }

    mutating func clock() {
        guard period != 0 else { return }
        timer -= 1
        if timer <= 0 {
            timer = period
            if increase && volume < 15 { volume += 1 } else if !increase && volume > 0 { volume -= 1 }
        }
    }
}

/// Channels 1 and 2: square waves; channel 1 adds a frequency sweep.
struct SquareChannel {
    static let duties: [[Bool]] = [
        [false, false, false, false, false, false, false, true],
        [true, false, false, false, false, false, false, true],
        [true, false, false, false, false, true, true, true],
        [false, true, true, true, true, true, true, false],
    ]

    var enabled = false
    var envelope = Envelope()
    var duty = 0
    var step = 0
    var frequency = 0
    var timer = 0
    var length = 0
    var lengthEnabled = false

    // Sweep (channel 1 only).
    var sweepPeriod = 0
    var sweepNegate = false
    var sweepShift = 0
    var sweepTimer = 0
    var sweepEnabled = false
    var shadowFrequency = 0

    var period: Int { (2048 - frequency) * 16 }

    var output: Int {
        guard enabled else { return 0 }
        return SquareChannel.duties[duty][step] ? envelope.volume : -envelope.volume
    }

    mutating func advance(_ cycles: Int) {
        timer -= cycles
        while timer <= 0 {
            timer += period
            step = (step + 1) & 7
        }
    }

    mutating func trigger() {
        enabled = envelope.dacEnabled
        if length == 0 { length = 64 }
        timer = period
        envelope.trigger()
        shadowFrequency = frequency
        sweepTimer = sweepPeriod == 0 ? 8 : sweepPeriod
        sweepEnabled = sweepPeriod != 0 || sweepShift != 0
        if sweepShift != 0 { _ = sweepCalculate() }
    }

    mutating func clockLength() {
        if lengthEnabled && length > 0 {
            length -= 1
            if length == 0 { enabled = false }
        }
    }

    private mutating func sweepCalculate() -> Int {
        var f = shadowFrequency >> sweepShift
        f = sweepNegate ? shadowFrequency - f : shadowFrequency + f
        if f > 2047 { enabled = false }
        return f
    }

    mutating func clockSweep() {
        sweepTimer -= 1
        guard sweepTimer <= 0 else { return }
        sweepTimer = sweepPeriod == 0 ? 8 : sweepPeriod
        guard sweepEnabled && sweepPeriod != 0 else { return }
        let f = sweepCalculate()
        if f <= 2047 && sweepShift != 0 {
            shadowFrequency = f
            frequency = f
            _ = sweepCalculate()
        }
    }
}

/// Channel 3: 4-bit samples from wave RAM (one or two 32-sample banks).
struct WaveChannel {
    var enabled = false
    var dacEnabled = false
    var twoBanks = false
    var bank = 0
    var frequency = 0
    var timer = 0
    var position = 0
    var length = 0
    var lengthEnabled = false
    var volumeCode = 0
    var force75 = false
    var ram = [UInt8](repeating: 0, count: 32)

    var period: Int { (2048 - frequency) * 8 }

    mutating func advance(_ cycles: Int) {
        timer -= cycles
        let count = twoBanks ? 64 : 32
        while timer <= 0 {
            timer += period
            position = (position + 1) % count
        }
    }

    var output: Int {
        guard enabled && dacEnabled else { return 0 }
        let playBank = twoBanks ? (bank + position / 32) & 1 : bank
        let byte = ram[playBank * 16 + (position & 31) / 2]
        let sample = Int(position & 1 == 0 ? byte >> 4 : byte & 0xF) - 8
        if force75 { return sample * 3 / 4 * 2 }
        switch volumeCode {
        case 1: return sample * 2
        case 2: return sample
        case 3: return sample / 2
        default: return 0
        }
    }

    mutating func trigger() {
        enabled = dacEnabled
        if length == 0 { length = 256 }
        timer = period
        position = 0
    }

    mutating func clockLength() {
        if lengthEnabled && length > 0 {
            length -= 1
            if length == 0 { enabled = false }
        }
    }
}

/// Channel 4: noise from a 15- or 7-bit LFSR.
struct NoiseChannel {
    var enabled = false
    var envelope = Envelope()
    var divisor = 0
    var shift = 0
    var narrow = false
    var lfsr: UInt16 = 0x7FFF
    var timer = 0
    var length = 0
    var lengthEnabled = false

    var period: Int { ((divisor == 0 ? 8 : divisor * 16) << shift) * 4 }

    var output: Int {
        guard enabled else { return 0 }
        return lfsr & 1 == 0 ? envelope.volume : -envelope.volume
    }

    mutating func advance(_ cycles: Int) {
        timer -= cycles
        let p = period
        while timer <= 0 {
            timer += p
            let bit = (lfsr ^ (lfsr >> 1)) & 1
            lfsr = (lfsr >> 1) | (bit << 14)
            if narrow { lfsr = (lfsr & ~0x40) | (bit << 6) }
        }
    }

    mutating func trigger() {
        enabled = envelope.dacEnabled
        if length == 0 { length = 64 }
        timer = period
        envelope.trigger()
        lfsr = narrow ? 0x7F : 0x7FFF
    }

    mutating func clockLength() {
        if lengthEnabled && length > 0 {
            length -= 1
            if length == 0 { enabled = false }
        }
    }
}

/// 32-byte sound FIFO feeding a Direct Sound channel.
struct SoundFIFO {
    var buffer = [Int8](repeating: 0, count: 32)
    var readPos = 0
    var writePos = 0
    var count = 0
    var current: Int8 = 0

    mutating func push(_ v: UInt8) {
        guard count < 32 else { return }
        buffer[writePos] = Int8(bitPattern: v)
        writePos = (writePos + 1) & 31
        count += 1
    }

    mutating func pop() {
        guard count > 0 else { return }
        current = buffer[readPos]
        readPos = (readPos + 1) & 31
        count -= 1
    }

    mutating func reset() { readPos = 0; writePos = 0; count = 0 }
}
