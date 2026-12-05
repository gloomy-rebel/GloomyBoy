import Foundation

/// The BIOS sound driver (the "MusicPlayer" engine behind SWI 0x1A-0x1E, 0x20-0x24 and
/// 0x28-0x2A), reimplemented natively. It works on the game's own structures in RAM: the
/// `SoundInfo` area whose address the driver keeps at 0x03007FF0, its Direct Sound channels and
/// PCM double buffer, and the `MusicPlayerInfo` / `MusicPlayerTrack` records of each player.
///
/// The engine calls back into the game (CGB sound, note and command handlers it may replace),
/// and games call engine functions through pointers the BIOS hands out. Every BIOS entry point
/// is therefore a two-instruction trampoline in the stub image (`swi <trap>; bx lr`), and
/// calls from the engine to an address outside the BIOS run that guest code to completion.
extension HLEBios {
    // MARK: Layout

    static let soundIdent: UInt32 = 0x6873_6D53 // "Smsh"
    static let soundInfoPointer: UInt32 = 0x0300_7FF0
    static let pcmBufferSize = 1584

    /// Trampolines for the 36 SoundGetJumpList entries, 8 bytes apart.
    static let soundJumpCode: UInt32 = 0x3000
    static let soundJumpCount = 36
    static let mplayMainAddress: UInt32 = 0x3120
    static let plyNoteAddress: UInt32 = 0x3128
    /// `bx lr`: the default for callbacks the game has not supplied.
    static let soundDummyAddress: UInt32 = 0x3130
    /// Guest code called from the engine returns here; execution never reaches it.
    static let guestReturnAddress: UInt32 = 0x3134
    /// The jump table itself, which SoundDriverInit points `SoundInfo.MPlayJumpTable` at.
    static let soundJumpTable: UInt32 = 0x3140
    /// SWI numbers the trampolines use (unused by the real BIOS).
    static let soundTrapBase = 0x80
    static let mplayMainTrap = 0xA4
    static let plyNoteTrap = 0xA5

    static func soundJumpEntry(_ i: Int) -> UInt32 { soundJumpCode + UInt32(i) * 8 }

    /// Adds the trampolines and jump table to the BIOS stub image.
    static func addSoundStubs(_ words: inout [UInt32]) {
        func trampoline(_ address: UInt32, trap: Int) {
            words[Int(address) / 4] = 0xEF00_0000 | UInt32(trap) << 16 // swi #trap << 16
            words[Int(address) / 4 + 1] = 0xE12F_FF1E                 // bx lr
        }
        for i in 0..<soundJumpCount {
            trampoline(soundJumpEntry(i), trap: soundTrapBase + i)
            words[Int(soundJumpTable) / 4 + i] = soundJumpEntry(i)
        }
        trampoline(mplayMainAddress, trap: mplayMainTrap)
        trampoline(plyNoteAddress, trap: plyNoteTrap)
        words[Int(soundDummyAddress) / 4] = 0xE12F_FF1E      // bx lr
        words[Int(guestReturnAddress) / 4] = 0xEAFF_FFFE     // b .
    }

    // SoundInfo fields.
    private enum Info {
        static let ident: UInt32 = 0x00, dmaCounter: UInt32 = 0x04, reverb: UInt32 = 0x05
        static let maxChans: UInt32 = 0x06, masterVolume: UInt32 = 0x07, freq: UInt32 = 0x08
        static let dmaPeriod: UInt32 = 0x0B, samplesPerVBlank: UInt32 = 0x10, pcmFreq: UInt32 = 0x14
        static let divFreq: UInt32 = 0x18, cgbChans: UInt32 = 0x1C, mplayMainHead: UInt32 = 0x20
        static let musicPlayerHead: UInt32 = 0x24, cgbSound: UInt32 = 0x28, cgbOscOff: UInt32 = 0x2C
        static let midiKeyToCgbFreq: UInt32 = 0x30, jumpTable: UInt32 = 0x34, plyNote: UInt32 = 0x38
        static let extVolPit: UInt32 = 0x3C, chans: UInt32 = 0x50, pcmBuffer: UInt32 = 0x350
        static let size: UInt32 = 0xFB0
    }

    // SoundChannel fields (CGB channels share the first 0x38 bytes' layout).
    private enum Chan {
        static let flags: UInt32 = 0x00, type: UInt32 = 0x01, rightVolume: UInt32 = 0x02
        static let leftVolume: UInt32 = 0x03, attack: UInt32 = 0x04, decay: UInt32 = 0x05
        static let sustain: UInt32 = 0x06, release: UInt32 = 0x07, key: UInt32 = 0x08
        static let envelope: UInt32 = 0x09, envelopeRight: UInt32 = 0x0A, envelopeLeft: UInt32 = 0x0B
        static let echoVolume: UInt32 = 0x0C, echoLength: UInt32 = 0x0D, gateTime: UInt32 = 0x10
        static let midiKey: UInt32 = 0x11, velocity: UInt32 = 0x12, priority: UInt32 = 0x13
        static let rhythmPan: UInt32 = 0x14, count: UInt32 = 0x18, fraction: UInt32 = 0x1C
        static let frequency: UInt32 = 0x20, wave: UInt32 = 0x24, current: UInt32 = 0x28
        static let track: UInt32 = 0x2C, prev: UInt32 = 0x30, next: UInt32 = 0x34
        static let cgbModify: UInt32 = 0x1D, cgbLength: UInt32 = 0x1E, cgbSweep: UInt32 = 0x1F
        static let size: UInt32 = 0x40

        static let start: UInt8 = 0x80, stop: UInt8 = 0x40, loop: UInt8 = 0x10, echo: UInt8 = 0x04
        static let envelopeMask: UInt8 = 0x03, attackPhase: UInt8 = 3, decayPhase: UInt8 = 2
        static let on: UInt8 = 0xC7
    }

    // MusicPlayerInfo fields.
    private enum Player {
        static let song: UInt32 = 0x00, status: UInt32 = 0x04, trackCount: UInt32 = 0x08
        static let priority: UInt32 = 0x09, cmd: UInt32 = 0x0A, clock: UInt32 = 0x0C
        static let memAccArea: UInt32 = 0x18, tempoD: UInt32 = 0x1C, tempoU: UInt32 = 0x1E
        static let tempoI: UInt32 = 0x20, tempoC: UInt32 = 0x22, fadeOI: UInt32 = 0x24
        static let fadeOC: UInt32 = 0x26, fadeOV: UInt32 = 0x28, tracks: UInt32 = 0x2C
        static let tone: UInt32 = 0x30, ident: UInt32 = 0x34, mainNext: UInt32 = 0x38
        static let playerNext: UInt32 = 0x3C

        static let pause: UInt32 = 0x8000_0000
    }

    // MusicPlayerTrack fields.
    private enum Track {
        static let flags: UInt32 = 0x00, wait: UInt32 = 0x01, patternLevel: UInt32 = 0x02
        static let repeatCount: UInt32 = 0x03, gateTime: UInt32 = 0x04, key: UInt32 = 0x05
        static let velocity: UInt32 = 0x06, runningStatus: UInt32 = 0x07, keyM: UInt32 = 0x08
        static let pitM: UInt32 = 0x09, keyShift: UInt32 = 0x0A, keyShiftX: UInt32 = 0x0B
        static let tune: UInt32 = 0x0C, pitX: UInt32 = 0x0D, bend: UInt32 = 0x0E
        static let bendRange: UInt32 = 0x0F, volMR: UInt32 = 0x10, volML: UInt32 = 0x11
        static let vol: UInt32 = 0x12, volX: UInt32 = 0x13, pan: UInt32 = 0x14, panX: UInt32 = 0x15
        static let modM: UInt32 = 0x16, mod: UInt32 = 0x17, modT: UInt32 = 0x18
        static let lfoSpeed: UInt32 = 0x19, lfoSpeedC: UInt32 = 0x1A, lfoDelay: UInt32 = 0x1B
        static let lfoDelayC: UInt32 = 0x1C, priority: UInt32 = 0x1D, echoVolume: UInt32 = 0x1E
        static let echoLength: UInt32 = 0x1F, chan: UInt32 = 0x20, tone: UInt32 = 0x24
        static let cmdPtr: UInt32 = 0x40, patternStack: UInt32 = 0x44
        static let size: UInt32 = 0x50

        static let volSet: UInt8 = 0x01, volChange: UInt8 = 0x03, pitSet: UInt8 = 0x04
        static let pitChange: UInt8 = 0x0C, start: UInt8 = 0x40, exists: UInt8 = 0x80
    }

    /// Ticks for wait commands 0x80-0xB0 and note lengths 0xCF-0xFF.
    private static let clockTable: [UInt8] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24,
        28, 30, 32, 36, 40, 42, 44, 48, 52, 54, 56, 60, 64, 66, 68, 72, 76, 78, 80, 84, 88, 90, 92, 96,
    ]

    /// PCM samples mixed per frame for sample-rate settings 1-12 (5734 Hz ... 42048 Hz).
    private static let samplesPerVBlank: [UInt32] = [96, 132, 176, 224, 264, 304, 352, 448, 528, 608, 672, 704]

    /// 2^31 * 2^(n/12): one octave of note frequencies.
    private static let freqTable: [UInt32] = (0..<12).map { UInt32(2_147_483_648.0 * pow(2.0, Double($0) / 12)) }

    // MARK: SWI entry

    /// Runs sound SWI `number`; returns false for numbers that are not sound calls.
    func handleSound(_ number: Int, cpu: CPU) -> Bool {
        let r = cpu.r
        switch number {
        case 0x1A: soundInit(r[0])
        case 0x1B: soundMode(r[0])
        case 0x1C: soundMain()
        case 0x1D: soundVSync()
        case 0x1E: soundClear()
        case 0x20: playerOpen(r[0], tracks: r[1], count: r[2])
        case 0x21: playerStart(r[0], song: r[1])
        case 0x22: playerStop(r[0])
        case 0x23: playerContinue(r[0])
        case 0x24: playerFadeOut(r[0], speed: UInt16(truncatingIfNeeded: r[1]))
        case 0x28: vsyncOff()
        case 0x29: vsyncOn()
        case 0x2A:
            for i in 0..<HLEBios.soundJumpCount { w32(r[0] &+ UInt32(i) * 4, HLEBios.soundJumpEntry(i)) }
        case HLEBios.soundTrapBase..<(HLEBios.soundTrapBase + HLEBios.soundJumpCount):
            r[0] = jumpEntry(number - HLEBios.soundTrapBase, [r[0], r[1], r[2], r[3]])
        case HLEBios.mplayMainTrap: mplayMain(r[0])
        case HLEBios.plyNoteTrap: plyNote(r[0], player: r[1], track: r[2])
        default: return false
        }
        return true
    }

    // MARK: Calls between engine and game

    private var soundInfo: UInt32 { r32(HLEBios.soundInfoPointer) }

    /// Calls `function` with up to four arguments: natively for the BIOS's own entry points,
    /// otherwise by running the game's code until it returns. Returns r0.
    @discardableResult
    private func call(_ function: UInt32, _ args: [UInt32]) -> UInt32 {
        let a = function & ~1
        if a < 0x4000 {
            let jump = HLEBios.soundJumpCode
            if a >= jump && a < jump + UInt32(HLEBios.soundJumpCount) * 8 && (a - jump) % 8 == 0 {
                return jumpEntry(Int((a - jump) / 8), args)
            }
            if a == HLEBios.mplayMainAddress { mplayMain(args[0]) }
            if a == HLEBios.plyNoteAddress { plyNote(args[0], player: args[1], track: args[2]) }
            return args.first ?? 0 // the dummy callback, or no function at all
        }
        return callGuest(function, args)
    }

    /// Runs guest code the way the BIOS does: in system mode with the caller's IRQ setting,
    /// returning to the BIOS. Every register is put back afterwards.
    private func callGuest(_ function: UInt32, _ args: [UInt32]) -> UInt32 {
        let region = function >> 24
        guard region == 0x02 || region == 0x03 || (0x08...0x0D).contains(region),
              let cpu, let runGuest else { return 0 }
        let saved = (0..<16).map { cpu.r[$0] }
        let cpsr = cpu.cpsr, pipeline = cpu.pipeline, flushed = cpu.flushed
        let banks = (cpu.bankR13, cpu.bankR14, cpu.spsrBank, cpu.userHigh, cpu.fiqHigh)
        let inBIOS = bus.executingBIOS

        cpu.setCPSR(CPUMode.system.rawValue | (cpsr & 0x80))
        for (i, v) in args.prefix(4).enumerated() { cpu.r[i] = v }
        cpu.r[14] = HLEBios.guestReturnAddress
        cpu.thumb = function & 1 != 0
        cpu.writePC(function)
        cpu.flushed = false
        _ = runGuest(HLEBios.guestReturnAddress, 4_000_000)
        let result = cpu.r[0]

        cpu.setCPSR(cpsr)
        (cpu.bankR13, cpu.bankR14, cpu.spsrBank, cpu.userHigh, cpu.fiqHigh) = banks
        for i in 0..<16 { cpu.r[i] = saved[i] }
        cpu.pipeline = pipeline
        cpu.flushed = flushed
        bus.executingBIOS = inBIOS
        return result
    }

    /// The jump-list functions, called with (player, track) or the arguments noted.
    private func jumpEntry(_ index: Int, _ args: [UInt32]) -> UInt32 {
        let a0 = args.count > 0 ? args[0] : 0, a1 = args.count > 1 ? args[1] : 0
        switch index {
        case 1: plyGoto(a1)
        case 2: plyPattern(a1)
        case 3: plyPatternEnd(a1)
        case 4: plyRepeat(a1)
        case 8: plyMemoryAccess(a0, a1)
        case 9: w8(a1 + Track.priority, readArg(a1))
        case 10:
            let tempo = UInt32(readArg(a1)) * 2
            w16(a0 + Player.tempoD, UInt16(tempo))
            w16(a0 + Player.tempoI, UInt16(truncatingIfNeeded: (tempo * UInt32(r16(a0 + Player.tempoU))) >> 8))
        case 11: setTrackByte(a1, Track.keyShift, readArg(a1), flag: Track.pitChange)
        case 12:
            let tone = r32(a0 + Player.tone) &+ UInt32(readArg(a1)) * 12
            for i in UInt32(0)..<12 { w8(a1 + Track.tone + i, r8(tone + i)) }
        case 13: setTrackByte(a1, Track.vol, readArg(a1), flag: Track.volChange)
        case 14: setTrackByte(a1, Track.pan, readArg(a1) &- 0x40, flag: Track.volChange)
        case 15: setTrackByte(a1, Track.bend, readArg(a1) &- 0x40, flag: Track.pitChange)
        case 16: setTrackByte(a1, Track.bendRange, readArg(a1), flag: Track.pitChange)
        case 17:
            w8(a1 + Track.lfoSpeed, readArg(a1))
            if r8(a1 + Track.lfoSpeed) == 0 { clearModulation(a1) }
        case 18: w8(a1 + Track.lfoDelay, readArg(a1))
        case 19:
            w8(a1 + Track.mod, readArg(a1))
            if r8(a1 + Track.mod) == 0 { clearModulation(a1) }
        case 20:
            let type = readArg(a1)
            if r8(a1 + Track.modT) != type {
                w8(a1 + Track.modT, type)
                w8(a1, r8(a1) | Track.volChange | Track.pitChange)
            }
        case 23: setTrackByte(a1, Track.tune, readArg(a1) &- 0x40, flag: Track.pitChange)
        case 27:
            let register = readArg(a1)
            w8(0x0400_0060 + UInt32(register), readArg(a1))
        case 29: plyEndTie(a1)
        case 30: sampleFreqSet(a0)
        case 31: trackStop(a1)
        case 32: fadeOutBody(a0)
        case 33: trackVolumeAndPitch(a1)
        case 34: clearChain(a0)
        case 35: for i in stride(from: UInt32(0), to: 64, by: 4) { w32(a0 &+ i, 0) }
        default: plyFine(a1) // 0xB1 and the unused command numbers
        }
        return a0
    }

    // MARK: Driver setup (SWI 0x1A, 0x1B, 0x28, 0x29)

    private func stopSoundDMA() {
        w16(0x0400_00C6, 0x0400) // DMA1: 32-bit, disabled
        w16(0x0400_00D2, 0x0400) // DMA2
    }

    private func soundInit(_ si: UInt32) {
        w32(si, 0)
        stopSoundDMA()
        w16(0x0400_0084, 0x0080)            // master enable
        w16(0x0400_0082, 0xA90E)            // FIFO A right, FIFO B left, timer 0, reset, full volume
        w16(0x0400_0088, (bus.io16(0x88) & 0x3FFF) | 0x4000)
        w32(0x0400_00BC, si + Info.pcmBuffer)
        w32(0x0400_00C0, 0x0400_00A0)
        w32(0x0400_00C8, si + Info.pcmBuffer + UInt32(HLEBios.pcmBufferSize))
        w32(0x0400_00CC, 0x0400_00A4)
        w32(HLEBios.soundInfoPointer, si)
        for o in stride(from: UInt32(0), to: Info.size, by: 4) { w32(si + o, 0) }
        w8(si + Info.maxChans, 8)
        w8(si + Info.masterVolume, 15)
        w32(si + Info.plyNote, HLEBios.plyNoteAddress)
        for f in [Info.cgbSound, Info.cgbOscOff, Info.midiKeyToCgbFreq, Info.extVolPit] {
            w32(si + f, HLEBios.soundDummyAddress)
        }
        w32(si + Info.jumpTable, HLEBios.soundJumpTable)
        sampleFreqSet(4 << 16) // 13379 Hz
        w32(si, HLEBios.soundIdent)
    }

    /// SWI 0x1B. Mode bits: reverb 0-7, channels 8-11, volume 12-15, rate 16-19, DA bits 20-23.
    private func soundMode(_ mode: UInt32) {
        let si = soundInfo
        guard r32(si) == HLEBios.soundIdent else { return }
        w32(si, HLEBios.soundIdent + 1)
        if mode & 0xFF != 0 { w8(si + Info.reverb, UInt8(mode & 0x7F)) }
        if mode & 0xF00 != 0 {
            w8(si + Info.maxChans, UInt8((mode >> 8) & 0xF))
            for c in UInt32(0)..<12 { w8(si + Info.chans + c * Chan.size, 0) }
        }
        if mode & 0xF000 != 0 { w8(si + Info.masterVolume, UInt8((mode >> 12) & 0xF)) }
        if mode & 0xF0_0000 != 0 {
            let resolution = UInt16((mode & 0x30_0000) >> 6) // bits 14-15 of SOUNDBIAS
            w16(0x0400_0088, (bus.io16(0x88) & 0x3FFF) | resolution)
        }
        if mode & 0xF_0000 != 0 {
            vsyncOff()
            sampleFreqSet(mode)
        }
        w32(si, HLEBios.soundIdent)
    }

    private func sampleFreqSet(_ mode: UInt32) {
        let si = soundInfo
        let index = Int(min(max((mode >> 16) & 0xF, 1), 12))
        let samples = HLEBios.samplesPerVBlank[index - 1]
        w8(si + Info.freq, UInt8(index))
        w32(si + Info.samplesPerVBlank, samples)
        w8(si + Info.dmaPeriod, UInt8(UInt32(HLEBios.pcmBufferSize) / samples))
        let pcmFreq = (597_275 * samples + 5000) / 10_000 // samples per second at 59.7275 Hz
        w32(si + Info.pcmFreq, pcmFreq)
        w32(si + Info.divFreq, (16_777_216 / pcmFreq + 1) >> 1)
        // Timer 0 overflows once per sample: a frame's worth of samples per 280896 cycles.
        w16(0x0400_0102, 0)
        w16(0x0400_0100, UInt16(truncatingIfNeeded: 0x10000 - 280_896 / Int(samples)))
        vsyncOn()
        w16(0x0400_0102, 0x0080)
    }

    private func vsyncOff() {
        let si = soundInfo
        let ident = r32(si)
        guard ident == HLEBios.soundIdent || ident == HLEBios.soundIdent + 1 else { return }
        w32(si, ident + 10)
        stopSoundDMA()
        for o in stride(from: UInt32(0), to: UInt32(HLEBios.pcmBufferSize * 2), by: 4) {
            w32(si + Info.pcmBuffer + o, 0)
        }
    }

    private func vsyncOn() {
        let si = soundInfo
        let ident = r32(si)
        guard ident != HLEBios.soundIdent else { return }
        w16(0x0400_00C6, 0xB600) // enable, FIFO timing, repeat, 32-bit
        w16(0x0400_00D2, 0xB600)
        w8(si + Info.dmaCounter, 0)
        w32(si, ident &- 10)
    }

    // MARK: Per-frame calls (SWI 0x1C, 0x1D, 0x1E)

    /// SWI 0x1D, called once per frame right after VBlank: restarts the DMA at the start of
    /// the PCM buffer each time it has played the whole buffer.
    private func soundVSync() {
        let si = soundInfo
        guard r32(si) &- HLEBios.soundIdent <= 1 else { return }
        let counter = Int(r8(si + Info.dmaCounter)) - 1
        if counter > 0 {
            w8(si + Info.dmaCounter, UInt8(counter))
            return
        }
        w8(si + Info.dmaCounter, r8(si + Info.dmaPeriod))
        w16(0x0400_00C6, 0x0400); w16(0x0400_00D2, 0x0400)
        w16(0x0400_00C6, 0xB600); w16(0x0400_00D2, 0xB600)
    }

    /// SWI 0x1C: runs the music players, the game's CGB sound routine, then mixes one frame.
    private func soundMain() {
        let si = soundInfo
        guard r32(si) == HLEBios.soundIdent else { return }
        w32(si, HLEBios.soundIdent + 1)
        let head = r32(si + Info.mplayMainHead)
        if head != 0 { call(head, [r32(si + Info.musicPlayerHead)]) }
        call(r32(si + Info.cgbSound), [])
        mix(si)
        w32(si, HLEBios.soundIdent)
    }

    private func soundClear() {
        let si = soundInfo
        guard r32(si) == HLEBios.soundIdent else { return }
        w32(si, HLEBios.soundIdent + 1)
        for c in UInt32(0)..<12 { w8(si + Info.chans + c * Chan.size, 0) }
        let cgb = r32(si + Info.cgbChans)
        if cgb != 0 {
            for i in UInt32(1)...4 {
                call(r32(si + Info.cgbOscOff), [i])
                w8(cgb + (i - 1) * Chan.size, 0)
            }
        }
        w32(si, HLEBios.soundIdent)
    }

    // MARK: Mixer

    /// Mixes the Direct Sound channels into the part of the PCM buffer the DMA plays next frame:
    /// envelope, volume, pitch stepping with linear interpolation, looping and reverb.
    private func mix(_ si: UInt32) {
        let samples = Int(r32(si + Info.samplesPerVBlank))
        guard samples > 0 && samples <= 704 else { return }
        let counter = Int(r8(si + Info.dmaCounter)), period = Int(r8(si + Info.dmaPeriod))
        let offset = counter > 1 ? (period - (counter - 1)) * samples : 0
        guard offset >= 0 && offset + samples <= HLEBios.pcmBufferSize else { return }
        let half = UInt32(HLEBios.pcmBufferSize)
        let right = si + Info.pcmBuffer + UInt32(offset), left = right + half

        var outR = [Int](repeating: 0, count: samples), outL = outR
        let reverb = Int(r8(si + Info.reverb))
        if reverb != 0 {
            // Feedback from the chunk after this one, which still holds an earlier frame.
            let other = counter == 2 ? si + Info.pcmBuffer : right + UInt32(samples)
            for i in 0..<samples {
                let o = UInt32(i)
                var s = Int(s8(right + o)) + Int(s8(left + o)) + Int(s8(other + o)) + Int(s8(other + half + o))
                s = (s * reverb) >> 9
                if s & 0x80 != 0 { s += 1 }
                outR[i] = s; outL[i] = s
            }
        }

        let masterVolume = Int(r8(si + Info.masterVolume))
        let divFreq = r32(si + Info.divFreq)
        var active = 0
        for c in 0..<min(Int(r8(si + Info.maxChans)), 12) {
            let ch = si + Info.chans + UInt32(c) * Chan.size
            guard let (volumeR, volumeL) = updateEnvelope(ch, masterVolume: masterVolume) else { continue }
            active += 1
            mixChannel(ch, samples: samples, divFreq: divFreq, volumeR: volumeR, volumeL: volumeL,
                       right: &outR, left: &outL)
        }

        for i in 0..<samples {
            w8(right + UInt32(i), UInt8(truncatingIfNeeded: outR[i]))
            w8(left + UInt32(i), UInt8(truncatingIfNeeded: outL[i]))
        }
        scheduler.advance(samples * (2 + 6 * active))
    }

    /// Steps a channel's ADSR envelope; returns its right and left output volumes, or nil
    /// when the channel is silent.
    private func updateEnvelope(_ ch: UInt32, masterVolume: Int) -> (Int, Int)? {
        var flags = r8(ch + Chan.flags)
        guard flags & Chan.on != 0 else { return nil }
        var level = Int(r8(ch + Chan.envelope))

        func stopChannel() -> (Int, Int)? { w8(ch + Chan.flags, 0); return nil }
        func attack() {
            level += Int(r8(ch + Chan.attack))
            if level >= 0xFF { level = 0xFF; flags -= 1 }
        }
        /// Starts the pseudo echo once the note has faded, or ends the channel.
        func echoOrStop() -> Bool {
            level = Int(r8(ch + Chan.echoVolume))
            guard level != 0 else { return false }
            flags |= Chan.echo
            return true
        }

        if flags & Chan.start != 0 {
            if flags & Chan.stop != 0 { return stopChannel() }
            let wave = r32(ch + Chan.wave)
            let start = r32(ch + Chan.count)
            flags = Chan.attackPhase
            w32(ch + Chan.current, wave &+ 16 &+ start)
            w32(ch + Chan.count, r32(wave &+ 12) &- start)
            w32(ch + Chan.fraction, 0)
            level = 0
            if r8(wave &+ 3) & 0xC0 != 0 { flags |= Chan.loop }
            attack()
        } else if flags & Chan.echo != 0 {
            let length = r8(ch + Chan.echoLength)
            guard length > 1 else { return stopChannel() }
            w8(ch + Chan.echoLength, length - 1)
        } else if flags & Chan.stop != 0 {
            level = (level * Int(r8(ch + Chan.release))) >> 8
            if level <= Int(r8(ch + Chan.echoVolume)) && !echoOrStop() { return stopChannel() }
        } else {
            switch flags & Chan.envelopeMask {
            case Chan.decayPhase:
                level = (level * Int(r8(ch + Chan.decay))) >> 8
                let sustain = Int(r8(ch + Chan.sustain))
                if level <= sustain {
                    level = sustain
                    if sustain == 0 {
                        if !echoOrStop() { return stopChannel() }
                    } else {
                        flags -= 1
                    }
                }
            case Chan.attackPhase:
                attack()
            default:
                break
            }
        }
        w8(ch + Chan.flags, flags)
        w8(ch + Chan.envelope, UInt8(level))

        let volume = ((masterVolume + 1) * level) >> 4
        let volumeR = (Int(r8(ch + Chan.rightVolume)) * volume) >> 8
        let volumeL = (Int(r8(ch + Chan.leftVolume)) * volume) >> 8
        w8(ch + Chan.envelopeRight, UInt8(truncatingIfNeeded: volumeR))
        w8(ch + Chan.envelopeLeft, UInt8(truncatingIfNeeded: volumeL))
        return (volumeR, volumeL)
    }

    private func mixChannel(_ ch: UInt32, samples: Int, divFreq: UInt32, volumeR: Int, volumeL: Int,
                            right: inout [Int], left: inout [Int]) {
        let wave = r32(ch + Chan.wave)
        let looping = r8(ch + Chan.flags) & Chan.loop != 0
        let loopStart = r32(wave &+ 8)
        let loopPointer = wave &+ 16 &+ loopStart
        let loopLength = Int(Int32(bitPattern: r32(wave &+ 12) &- loopStart))
        var count = Int(Int32(bitPattern: r32(ch + Chan.count)))
        var pointer = r32(ch + Chan.current)
        var fraction = r32(ch + Chan.fraction) & 0x7F_FFFF
        let fixed = r8(ch + Chan.type) & 0x08 != 0
        let step = fixed ? 0x80_0000 : r32(ch + Chan.frequency) &* divFreq

        /// Moves to the next sample; false when a one-shot sample has ended.
        func advance() -> Bool {
            pointer &+= 1
            count -= 1
            if count > 0 { return true }
            guard looping && loopLength > 0 else { return false }
            pointer = loopPointer
            count = loopLength
            return true
        }

        var playing = count > 0
        var i = 0
        while i < samples && playing {
            let a = Int(s8(pointer))
            let s = fixed ? a : a + (((Int(s8(pointer &+ 1)) - a) * Int(fraction)) >> 23)
            right[i] += (s * volumeR) >> 8
            left[i] += (s * volumeL) >> 8
            i += 1
            let total = UInt64(fraction) + UInt64(step)
            fraction = UInt32(total & 0x7F_FFFF)
            var whole = total >> 23
            while whole > 0 && playing {
                playing = advance()
                whole -= 1
            }
        }
        if !playing { w8(ch + Chan.flags, 0) }
        w32(ch + Chan.count, UInt32(bitPattern: Int32(clamping: count)))
        w32(ch + Chan.fraction, fraction)
        w32(ch + Chan.current, pointer)
    }

    // MARK: Music players (SWI 0x20-0x24)

    private func playerOpen(_ player: UInt32, tracks: UInt32, count: UInt32) {
        guard count != 0 else { return }
        let si = soundInfo
        guard r32(si) == HLEBios.soundIdent else { return }
        w32(si, HLEBios.soundIdent + 1)
        let n = min(count, 16)
        for o in stride(from: UInt32(0), to: 64, by: 4) { w32(player + o, 0) }
        w32(player + Player.tracks, tracks)
        w8(player + Player.trackCount, UInt8(n))
        w32(player + Player.status, Player.pause)
        for t in 0..<n { w8(tracks + t * Track.size, 0) }
        let head = r32(si + Info.mplayMainHead)
        if head != 0 {
            w32(player + Player.mainNext, head)
            w32(player + Player.playerNext, r32(si + Info.musicPlayerHead))
        }
        w32(si + Info.musicPlayerHead, player)
        w32(si + Info.mplayMainHead, HLEBios.mplayMainAddress)
        w32(si, HLEBios.soundIdent)
        w32(player + Player.ident, HLEBios.soundIdent)
    }

    private func playerStart(_ player: UInt32, song: UInt32) {
        guard r32(player + Player.ident) == HLEBios.soundIdent else { return }
        w32(player + Player.ident, HLEBios.soundIdent + 1)
        w32(player + Player.status, 0)
        w32(player + Player.song, song)
        w32(player + Player.tone, r32(song + 4))
        w8(player + Player.priority, r8(song + 2))
        w32(player + Player.clock, 0)
        w16(player + Player.tempoD, 150)
        w16(player + Player.tempoI, 150)
        w16(player + Player.tempoU, 0x100)
        w16(player + Player.tempoC, 0)
        w16(player + Player.fadeOV, 0)
        let songTracks = UInt32(r8(song))
        let count = UInt32(r8(player + Player.trackCount))
        let tracks = r32(player + Player.tracks)
        for i in 0..<count {
            let track = tracks + i * Track.size
            trackStop(track)
            if i < songTracks {
                w8(track, Track.exists | Track.start)
                w32(track + Track.chan, 0)
                w32(track + Track.cmdPtr, r32(song + 8 + i * 4))
            } else {
                w8(track, 0)
            }
        }
        let reverb = r8(song + 3)
        if reverb & 0x80 != 0 { soundMode(UInt32(reverb)) }
        w32(player + Player.ident, HLEBios.soundIdent)
    }

    private func playerStop(_ player: UInt32) {
        guard r32(player + Player.ident) == HLEBios.soundIdent else { return }
        w32(player + Player.ident, HLEBios.soundIdent + 1)
        w32(player + Player.status, r32(player + Player.status) | Player.pause)
        forEachTrack(player) { trackStop($0) }
        w32(player + Player.ident, HLEBios.soundIdent)
    }

    private func playerContinue(_ player: UInt32) {
        guard r32(player + Player.ident) == HLEBios.soundIdent else { return }
        w32(player + Player.status, r32(player + Player.status) & ~Player.pause)
    }

    private func playerFadeOut(_ player: UInt32, speed: UInt16) {
        guard r32(player + Player.ident) == HLEBios.soundIdent else { return }
        w16(player + Player.fadeOC, speed)
        w16(player + Player.fadeOI, speed)
        w16(player + Player.fadeOV, 64 << 2)
    }

    private func forEachTrack(_ player: UInt32, _ body: (UInt32) -> Void) {
        let tracks = r32(player + Player.tracks)
        for i in 0..<UInt32(r8(player + Player.trackCount)) { body(tracks + i * Track.size) }
    }

    /// Each channel in a track's list, read ahead so the body may unlink the channel.
    private func forEachChannel(_ track: UInt32, _ body: (UInt32) -> Void) {
        var ch = r32(track + Track.chan)
        var guardCount = 0
        while ch != 0 && guardCount < 64 {
            let next = r32(ch + Chan.next)
            body(ch)
            ch = next
            guardCount += 1
        }
    }

    // MARK: Sequencer

    /// MPlayMain: advances a player by this frame's ticks, then updates its channels' volume
    /// and pitch. Players opened earlier are run first through the chain.
    private func mplayMain(_ player: UInt32) {
        guard r32(player + Player.ident) == HLEBios.soundIdent else { return }
        w32(player + Player.ident, HLEBios.soundIdent + 1)
        defer { w32(player + Player.ident, HLEBios.soundIdent) }
        let next = r32(player + Player.mainNext)
        if next != 0 { call(next, [r32(player + Player.playerNext)]) }
        guard r32(player + Player.status) & Player.pause == 0 else { return }
        fadeOutBody(player)
        guard r32(player + Player.status) & Player.pause == 0 else { return }

        var tempo = UInt32(r16(player + Player.tempoC)) + UInt32(r16(player + Player.tempoI))
        while tempo >= 150 {
            var activeTracks: UInt32 = 0
            let tracks = r32(player + Player.tracks)
            for i in 0..<UInt32(r8(player + Player.trackCount)) {
                let track = tracks + i * Track.size
                guard r8(track) & Track.exists != 0 else { continue }
                activeTracks |= 1 << i
                tick(player, track)
            }
            w32(player + Player.clock, r32(player + Player.clock) &+ 1)
            if activeTracks == 0 {
                w32(player + Player.status, Player.pause)
                return
            }
            w32(player + Player.status, activeTracks)
            tempo -= 150
        }
        w16(player + Player.tempoC, UInt16(tempo))

        let si = soundInfo
        forEachTrack(player) { track in
            let flags = r8(track)
            guard flags & Track.exists != 0 && flags & (Track.volChange | Track.pitChange) != 0 else { return }
            trackVolumeAndPitch(track)
            let changed = r8(track)
            forEachChannel(track) { ch in
                guard r8(ch) & Chan.on != 0 else { clearChain(ch); return }
                let cgb = UInt32(r8(ch + Chan.type) & 7)
                if changed & Track.volChange != 0 {
                    setChannelVolume(ch, track)
                    if cgb != 0 { w8(ch + Chan.cgbModify, r8(ch + Chan.cgbModify) | 1) }
                }
                if changed & Track.pitChange != 0 {
                    let key = max(0, Int(r8(ch + Chan.key)) + Int(Int8(bitPattern: r8(track + Track.keyM))))
                    if cgb != 0 {
                        w32(ch + Chan.frequency, call(r32(si + Info.midiKeyToCgbFreq),
                                                      [cgb, UInt32(key), UInt32(r8(track + Track.pitM))]))
                        w8(ch + Chan.cgbModify, r8(ch + Chan.cgbModify) | 2)
                    } else {
                        w32(ch + Chan.frequency, midiKeyToFreq(r32(ch + Chan.wave), key, r8(track + Track.pitM)))
                    }
                }
            }
            w8(track, r8(track) & 0xF0)
        }
    }

    /// One tick of one track: gate times, then commands up to the next wait, then the LFO.
    private func tick(_ player: UInt32, _ track: UInt32) {
        forEachChannel(track) { ch in
            guard r8(ch) & Chan.on != 0 else { clearChain(ch); return }
            let gate = r8(ch + Chan.gateTime)
            if gate != 0 {
                w8(ch + Chan.gateTime, gate - 1)
                if gate == 1 { w8(ch, r8(ch) | Chan.stop) }
            }
        }
        if r8(track) & Track.start != 0 {
            for o in stride(from: UInt32(0), to: 0x40, by: 4) { w32(track + o, 0) }
            w8(track, Track.exists)
            w8(track + Track.bendRange, 2)
            w8(track + Track.volX, 64)
            w8(track + Track.lfoSpeed, 22)
            w8(track + Track.tone, 1)
        }

        let si = soundInfo
        let table = r32(si + Info.jumpTable)
        var commands = 0
        while r8(track + Track.wait) == 0 {
            commands += 1
            if commands > 1000 { plyFine(track); return } // a song with no waits would never end
            var cp = r32(track + Track.cmdPtr)
            var cmd = r8(cp)
            if cmd < 0x80 {
                cmd = r8(track + Track.runningStatus)
                if cmd < 0x80 { plyFine(track); return } // data with no command before it
            } else {
                cp &+= 1
                w32(track + Track.cmdPtr, cp)
                if cmd >= 0xBD { w8(track + Track.runningStatus, cmd) }
            }
            if cmd >= 0xCF {
                call(r32(si + Info.plyNote), [UInt32(cmd - 0xCF), player, track])
            } else if cmd > 0xB0 {
                let index = Int(cmd - 0xB1)
                w8(player + Player.cmd, UInt8(index))
                if table == 0 || table < 0x4000 {
                    _ = jumpEntry(index, [player, track])
                } else {
                    call(r32(table + UInt32(index) * 4), [player, track])
                }
                if r8(track) == 0 { return }
            } else {
                w8(track + Track.wait, HLEBios.clockTable[Int(cmd) - 0x80])
            }
        }
        w8(track + Track.wait, r8(track + Track.wait) - 1)

        // LFO: a triangle wave that modulates pitch, volume or pan.
        let speed = r8(track + Track.lfoSpeed), depth = r8(track + Track.mod)
        guard speed != 0 && depth != 0 else { return }
        let delay = r8(track + Track.lfoDelayC)
        if delay != 0 { w8(track + Track.lfoDelayC, delay - 1); return }
        let phase = r8(track + Track.lfoSpeedC) &+ speed
        w8(track + Track.lfoSpeedC, phase)
        let wave = Int8(bitPattern: phase &- 0x40) < 0 ? Int(Int8(bitPattern: phase)) : 128 - Int(phase)
        let modM = UInt8(truncatingIfNeeded: (Int(depth) * wave) >> 6)
        guard modM != r8(track + Track.modM) else { return }
        w8(track + Track.modM, modM)
        let flag = r8(track + Track.modT) == 0 ? Track.pitChange : Track.volChange
        w8(track, r8(track) | flag)
    }

    /// Starts a note (commands 0xCF-0xFF): reads key, velocity and extra gate time, picks a
    /// channel by priority and sets it up from the track's voice.
    private func plyNote(_ index: UInt32, player: UInt32, track: UInt32) {
        let si = soundInfo
        w8(track + Track.gateTime, HLEBios.clockTable[Int(min(index, 48))])
        var cp = r32(track + Track.cmdPtr)
        if r8(cp) < 0x80 {
            w8(track + Track.key, r8(cp)); cp &+= 1
            if r8(cp) < 0x80 {
                w8(track + Track.velocity, r8(cp)); cp &+= 1
                if r8(cp) < 0x80 {
                    w8(track + Track.gateTime, r8(track + Track.gateTime) &+ r8(cp)); cp &+= 1
                }
            }
        }
        w32(track + Track.cmdPtr, cp)

        var key = r8(track + Track.key)
        var tone = track + Track.tone
        let trackType = r8(tone)
        var rhythmPan: UInt8 = 0
        if trackType & 0xC0 != 0 {
            // Key-split voices pick a sub-voice from a table; drum kits use the key directly.
            let sub = trackType & 0x40 != 0 ? r8(r32(tone + 8) &+ UInt32(key)) : key
            tone = r32(tone + 4) &+ UInt32(sub) * 12
            guard r8(tone) & 0xC0 == 0 else { return }
            if trackType & 0x80 != 0 {
                let pan = r8(tone + 3)
                if pan & 0x80 != 0 { rhythmPan = (pan &- 0xC0) &* 2 }
                key = r8(tone + 1)
            }
        }
        let type = r8(tone)
        let priority = UInt8(min(255, Int(r8(player + Player.priority)) + Int(r8(track + Track.priority))))
        let cgb = UInt32(type & 7)

        let ch: UInt32
        if cgb != 0 {
            let cgbChans = r32(si + Info.cgbChans)
            guard cgbChans != 0 else { return }
            let c = cgbChans + (cgb - 1) * Chan.size
            let flags = r8(c)
            let usable = flags & Chan.on == 0 || flags & Chan.stop != 0
                || r8(c + Chan.priority) < priority
                || (r8(c + Chan.priority) == priority && r32(c + Chan.track) >= track)
            guard usable else { return }
            ch = c
        } else {
            guard let c = pickChannel(si, priority: priority, track: track) else { return }
            ch = c
        }

        clearChain(ch)
        w32(ch + Chan.prev, 0)
        let first = r32(track + Track.chan)
        w32(ch + Chan.next, first)
        if first != 0 { w32(first + Chan.prev, ch) }
        w32(track + Track.chan, ch)
        w32(ch + Chan.track, track)

        w8(track + Track.lfoDelayC, r8(track + Track.lfoDelay))
        if r8(track + Track.lfoDelay) != 0 { clearModulation(track) }
        trackVolumeAndPitch(track)

        w8(ch + Chan.gateTime, r8(track + Track.gateTime))
        w8(ch + Chan.midiKey, r8(track + Track.key))
        w8(ch + Chan.velocity, r8(track + Track.velocity))
        w8(ch + Chan.priority, priority)
        w8(ch + Chan.key, key)
        w8(ch + Chan.rhythmPan, rhythmPan)
        w8(ch + Chan.type, type)
        w32(ch + Chan.wave, r32(tone + 4))
        for i in UInt32(0)..<4 { w8(ch + Chan.attack + i, r8(tone + 8 + i)) }
        w8(ch + Chan.echoVolume, r8(track + Track.echoVolume))
        w8(ch + Chan.echoLength, r8(track + Track.echoLength))
        setChannelVolume(ch, track)

        let pitchKey = max(0, Int(key) + Int(Int8(bitPattern: r8(track + Track.keyM))))
        if cgb != 0 {
            w8(ch + Chan.cgbLength, r8(tone + 2))
            let sweep = r8(tone + 3)
            w8(ch + Chan.cgbSweep, sweep & 0x80 == 0 && sweep & 0x70 != 0 ? sweep : 8)
            w32(ch + Chan.frequency, call(r32(si + Info.midiKeyToCgbFreq),
                                          [cgb, UInt32(pitchKey), UInt32(r8(track + Track.pitM))]))
        } else {
            w32(ch + Chan.count, 0)
            w32(ch + Chan.frequency, midiKeyToFreq(r32(ch + Chan.wave), pitchKey, r8(track + Track.pitM)))
        }
        w8(ch, Chan.start)
        w8(track, r8(track) & 0xF0)
    }

    /// A free Direct Sound channel, else a releasing one, else the lowest-priority one below
    /// `priority` (ties go to the channel of the later track).
    private func pickChannel(_ si: UInt32, priority: UInt8, track: UInt32) -> UInt32? {
        var best: UInt32?
        var bestPriority = priority
        var bestTrack = track
        var releasing = false
        for c in 0..<UInt32(min(r8(si + Info.maxChans), 12)) {
            let ch = si + Info.chans + c * Chan.size
            let flags = r8(ch)
            if flags & Chan.on == 0 { return ch }
            let p = r8(ch + Chan.priority), owner = r32(ch + Chan.track)
            if flags & Chan.stop != 0 {
                if !releasing {
                    releasing = true
                    best = ch; bestPriority = p; bestTrack = owner
                    continue
                }
            } else if releasing {
                continue
            }
            if p < bestPriority || (p == bestPriority && owner >= bestTrack) {
                best = ch; bestPriority = p; bestTrack = owner
            }
        }
        return best
    }

    /// Note frequency for a sample: its rate at middle C scaled by 2^((key - 60 + fine/256) / 12),
    /// with the same table interpolation as the BIOS.
    private func midiKeyToFreq(_ wave: UInt32, _ key: Int, _ fine: UInt8) -> UInt32 {
        var k = key, f = UInt64(fine) << 24
        if k > 178 { k = 178; f = 255 << 24 }
        func scale(_ k: Int) -> UInt32 { HLEBios.freqTable[k % 12] >> UInt32(14 - k / 12) }
        let low = scale(k), high = scale(k + 1)
        let interpolated = UInt64(low) + ((UInt64(high &- low) * f) >> 32)
        return UInt32(truncatingIfNeeded: (UInt64(r32(wave &+ 4)) * interpolated) >> 32)
    }

    private func setChannelVolume(_ ch: UInt32, _ track: UInt32) {
        let velocity = Int(r8(ch + Chan.velocity))
        let pan = Int(Int8(bitPattern: r8(ch + Chan.rhythmPan)))
        let right = ((128 + pan) * velocity * Int(r8(track + Track.volMR))) >> 14
        let left = ((127 - pan) * velocity * Int(r8(track + Track.volML))) >> 14
        w8(ch + Chan.rightVolume, UInt8(min(right, 0xFF)))
        w8(ch + Chan.leftVolume, UInt8(min(left, 0xFF)))
    }

    /// Recomputes a track's left/right volume and pitch offset from its controllers.
    private func trackVolumeAndPitch(_ track: UInt32) {
        let flags = r8(track)
        let modT = r8(track + Track.modT)
        let modM = Int(Int8(bitPattern: r8(track + Track.modM)))
        if flags & Track.volSet != 0 {
            var volume = (Int(r8(track + Track.vol)) * Int(r8(track + Track.volX))) >> 5
            if modT == 1 { volume = (volume * (modM + 128)) >> 7 }
            var pan = 2 * Int(Int8(bitPattern: r8(track + Track.pan))) + Int(Int8(bitPattern: r8(track + Track.panX)))
            if modT == 2 { pan += modM }
            pan = min(max(pan, -128), 127)
            w8(track + Track.volMR, UInt8(truncatingIfNeeded: ((pan + 128) * volume) >> 8))
            w8(track + Track.volML, UInt8(truncatingIfNeeded: ((127 - pan) * volume) >> 8))
        }
        if flags & Track.pitSet != 0 {
            let bend = Int(Int8(bitPattern: r8(track + Track.bend))) * Int(r8(track + Track.bendRange))
            var pitch = (Int(Int8(bitPattern: r8(track + Track.tune))) + bend) * 4
                + Int(Int8(bitPattern: r8(track + Track.keyShift))) << 8
                + Int(Int8(bitPattern: r8(track + Track.keyShiftX))) << 8
                + Int(r8(track + Track.pitX))
            if modT == 0 { pitch += 16 * modM }
            w8(track + Track.keyM, UInt8(truncatingIfNeeded: pitch >> 8))
            w8(track + Track.pitM, UInt8(truncatingIfNeeded: pitch))
        }
        w8(track, flags & ~(Track.pitSet | Track.volSet))
    }

    private func clearModulation(_ track: UInt32) {
        w8(track + Track.modM, 0)
        let flag = r8(track + Track.modT) == 0 ? Track.pitChange : Track.volChange
        w8(track, r8(track) | flag)
    }

    /// Stops all of a track's channels and detaches them from it.
    private func trackStop(_ track: UInt32) {
        guard r8(track) & Track.exists != 0 else { return }
        let si = soundInfo
        forEachChannel(track) { ch in
            if r8(ch) != 0 {
                let cgb = UInt32(r8(ch + Chan.type) & 7)
                if cgb != 0 { call(r32(si + Info.cgbOscOff), [cgb]) }
                w8(ch, 0)
            }
            w32(ch + Chan.track, 0)
        }
        w32(track + Track.chan, 0)
    }

    /// Unlinks a channel from its track's channel list.
    private func clearChain(_ ch: UInt32) {
        let track = r32(ch + Chan.track)
        guard track != 0 else { return }
        let next = r32(ch + Chan.next), prev = r32(ch + Chan.prev)
        if prev != 0 { w32(prev + Chan.next, next) } else { w32(track + Track.chan, next) }
        if next != 0 { w32(next + Chan.prev, prev) }
        w32(ch + Chan.track, 0)
    }

    /// Fades the player's volume down a step every `fadeOI` frames; stops it at silence.
    private func fadeOutBody(_ player: UInt32) {
        let interval = r16(player + Player.fadeOI)
        guard interval != 0 else { return }
        let countdown = r16(player + Player.fadeOC) &- 1
        w16(player + Player.fadeOC, countdown)
        guard countdown == 0 else { return }
        w16(player + Player.fadeOC, interval)
        let volume = Int(Int16(bitPattern: r16(player + Player.fadeOV))) - 16
        w16(player + Player.fadeOV, UInt16(truncatingIfNeeded: volume))
        if volume <= 0 {
            forEachTrack(player) { track in
                trackStop(track)
                w8(track, 0)
            }
            w32(player + Player.status, Player.pause)
            w16(player + Player.fadeOI, 0)
            return
        }
        forEachTrack(player) { track in
            guard r8(track) & Track.exists != 0 else { return }
            w8(track + Track.volX, UInt8(volume >> 2))
            w8(track, r8(track) | Track.volChange)
        }
    }

    // MARK: Command handlers

    /// The next byte of the track's commands.
    private func readArg(_ track: UInt32) -> UInt8 {
        let cp = r32(track + Track.cmdPtr)
        w32(track + Track.cmdPtr, cp &+ 1)
        return r8(cp)
    }

    private func readPointer(_ address: UInt32) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(r8(address &+ UInt32($1))) << UInt32($1 * 8) }
    }

    private func setTrackByte(_ track: UInt32, _ field: UInt32, _ value: UInt8, flag: UInt8) {
        w8(track + field, value)
        w8(track, r8(track) | flag)
    }

    /// 0xB1: releases the track's notes and ends it.
    private func plyFine(_ track: UInt32) {
        forEachChannel(track) { ch in
            if r8(ch) & Chan.on != 0 { w8(ch, r8(ch) | Chan.stop) }
            clearChain(ch)
        }
        w8(track, 0)
    }

    private func plyGoto(_ track: UInt32) {
        w32(track + Track.cmdPtr, readPointer(r32(track + Track.cmdPtr)))
    }

    /// 0xB3: calls a pattern, up to three levels deep.
    private func plyPattern(_ track: UInt32) {
        let level = r8(track + Track.patternLevel)
        guard level < 3 else { plyFine(track); return }
        w32(track + Track.patternStack + UInt32(level) * 4, r32(track + Track.cmdPtr) &+ 4)
        w8(track + Track.patternLevel, level + 1)
        plyGoto(track)
    }

    private func plyPatternEnd(_ track: UInt32) {
        let level = r8(track + Track.patternLevel)
        guard level != 0 else { return }
        w8(track + Track.patternLevel, level - 1)
        w32(track + Track.cmdPtr, r32(track + Track.patternStack + UInt32(level - 1) * 4))
    }

    /// 0xB5: count, then a target address. A count of zero repeats forever.
    private func plyRepeat(_ track: UInt32) {
        let count = readArg(track)
        if count == 0 { plyGoto(track); return }
        let done = r8(track + Track.repeatCount) &+ 1
        w8(track + Track.repeatCount, done)
        if done < count {
            plyGoto(track)
        } else {
            w8(track + Track.repeatCount, 0)
            w32(track + Track.cmdPtr, r32(track + Track.cmdPtr) &+ 4)
        }
    }

    /// 0xB9: arithmetic and conditional jumps on the player's memory-access area.
    private func plyMemoryAccess(_ player: UInt32, _ track: UInt32) {
        let op = readArg(track)
        let area = r32(player + Player.memAccArea)
        let address = area &+ UInt32(readArg(track))
        let data = readArg(track)
        let value = r8(address), other = r8(area &+ UInt32(data))
        let condition: Bool
        switch op {
        case 0: w8(address, data); return
        case 1: w8(address, value &+ data); return
        case 2: w8(address, value &- data); return
        case 3: w8(address, other); return
        case 4: w8(address, value &+ other); return
        case 5: w8(address, value &- other); return
        case 6: condition = value == data
        case 7: condition = value != data
        case 8: condition = value > data
        case 9: condition = value >= data
        case 10: condition = value <= data
        case 11: condition = value < data
        case 12: condition = value == other
        case 13: condition = value != other
        case 14: condition = value > other
        case 15: condition = value >= other
        case 16: condition = value <= other
        case 17: condition = value < other
        default: return
        }
        if condition { plyGoto(track) } else { w32(track + Track.cmdPtr, r32(track + Track.cmdPtr) &+ 4) }
    }

    /// 0xCE: releases the note with the given key (or the last key played).
    private func plyEndTie(_ track: UInt32) {
        let cp = r32(track + Track.cmdPtr)
        var key = r8(cp)
        if key < 0x80 {
            w8(track + Track.key, key)
            w32(track + Track.cmdPtr, cp &+ 1)
        } else {
            key = r8(track + Track.key)
        }
        var ch = r32(track + Track.chan)
        var guardCount = 0
        while ch != 0 && guardCount < 64 {
            let flags = r8(ch)
            if flags & (Chan.start | Chan.envelopeMask) != 0 && r8(ch + Chan.midiKey) == key {
                w8(ch, flags | Chan.stop)
                return
            }
            ch = r32(ch + Chan.next)
            guardCount += 1
        }
    }

    // MARK: Memory

    private func s8(_ a: UInt32) -> Int8 { Int8(bitPattern: bus.load8(a)) }
}
