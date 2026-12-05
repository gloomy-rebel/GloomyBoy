import XCTest
@testable import GloomyBoyCore

/// The high-level BIOS sound driver, driven the way games use it: init and mode SWIs once, then
/// VSync and Main every frame from a VBlank loop.
final class HLESoundTests: XCTestCase {
    private let soundInfo: UInt32 = 0x0300_1000
    private let player: UInt32 = 0x0300_2000
    private let tracks: UInt32 = 0x0300_2100
    private let callbackCount: UInt32 = 0x0300_3000

    /// Sets up the driver (8 channels, volume 15, 13379 Hz, 8-bit DA), opens a one-track player,
    /// optionally starts the song at `data + 0x60`, then calls VSync and Main once per frame.
    /// The game's CGB routine counts its calls. `data` marks where the test's ROM data begins.
    private func driverProgram(startSong: Bool) -> String {
        """
        .arm
            ldr r0, =0x03007FFC
            adr r1, irq
            str r1, [r0]
            mov r0, #0x04000000
            mov r1, #8
            strh r1, [r0, #4]          @ VBlank IRQ
            add r2, r0, #0x200
            mov r1, #1
            strh r1, [r2]              @ IE = VBlank
            strh r1, [r2, #8]          @ IME
            ldr r0, =\(soundInfo)
            swi #0x1A0000              @ SoundDriverInit
            ldr r0, =0x0094F800
            swi #0x1B0000              @ SoundDriverMode
            ldr r0, =\(soundInfo)
            adr r1, cgb_sound
            orr r1, r1, #1
            str r1, [r0, #0x28]        @ CgbSound callback (Thumb)
            ldr r0, =\(player)
            ldr r1, =\(tracks)
            mov r2, #1
            swi #0x200000              @ MusicPlayerOpen
        \(startSong ? """
            ldr r0, =\(player)
            adr r1, data
            add r1, r1, #0x60
            swi #0x210000              @ MusicPlayerStart
        """ : "")
            mov r4, #0x5A
        loop:
            swi #0x050000              @ VBlankIntrWait
            swi #0x1D0000              @ SoundDriverVSync
            swi #0x1C0000              @ SoundDriverMain
            add r4, r4, #0x100
            b loop
        irq:
            mov r0, #0x04000000
            add r0, r0, #0x200
            ldrh r1, [r0, #2]
            strh r1, [r0, #2]
            ldr r2, =0x03007FF8
            ldrh r3, [r2]
            orr r3, r3, r1
            strh r3, [r2]
            bx lr
        .thumb
        cgb_sound:
            ldr r0, =\(callbackCount)
            ldr r1, [r0]
            adds r1, #1
            str r1, [r0]
            movs r3, #0                @ caller-saved registers are fair game
            mov r12, r3
            bx lr
        .pool
        .align 2
        data:
        """
    }

    /// A looping square wave: 16 samples at +64, 16 at -64, recorded at 13379 Hz.
    private func squareWave() -> [UInt8] {
        var bytes: [UInt8] = [0, 0, 0, 0x40]                       // type, loop flag
        bytes += le32(13379 << 10) + le32(0) + le32(32)            // frequency, loop start, length
        bytes += [UInt8](repeating: 64, count: 16) + [UInt8](repeating: 0xC0, count: 16) + [64]
        return bytes
    }

    private func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }

    private func pad(_ bytes: [UInt8], to count: Int) -> [UInt8] {
        bytes + [UInt8](repeating: 0, count: count - bytes.count)
    }

    /// Builds the program followed by `data(base)`, where base is the ROM address of `data:`.
    private func makeDriverGBA(startSong: Bool, data: (UInt32) -> [UInt8]) throws -> GBA {
        let code = try Assembler.assemble(driverProgram(startSong: startSong))
        let base = 0x0800_0000 + UInt32(code.count)
        return try GBA(cartridge: Cartridge(data: code + data(base)))
    }

    private func s8(_ gba: GBA, _ a: UInt32) -> Int { Int(Int8(bitPattern: gba.bus.load8(a))) }

    func testInitSetsUpDriverAndHardware() throws {
        let gba = try makeDriverGBA(startSong: false) { _ in [] }
        runUntilIdle(gba, frames: 3)
        XCTAssertEqual(gba.bus.load32(0x0300_7FF0), soundInfo)
        XCTAssertEqual(gba.bus.load32(soundInfo), HLEBios.soundIdent, "unlocked between calls")
        XCTAssertEqual(gba.bus.load8(soundInfo + 6), 8, "channels")
        XCTAssertEqual(gba.bus.load8(soundInfo + 7), 15, "volume")
        XCTAssertEqual(gba.bus.load32(soundInfo + 0x10), 224, "samples per frame at 13379 Hz")
        XCTAssertEqual(gba.bus.load32(soundInfo + 0x14), 13379)
        XCTAssertEqual(gba.bus.load32(soundInfo + 0x18), 627, "2^23 / rate")
        XCTAssertEqual(gba.bus.load8(soundInfo + 0x0B), 7, "frames per buffer")
        XCTAssertEqual(gba.debugRead16(0x0400_0082), 0x210E, "FIFO reset bits are not stored")
        XCTAssertEqual(gba.debugRead16(0x0400_00C6), 0xB600, "DMA1 feeds FIFO A")
        XCTAssertEqual(gba.debugRead16(0x0400_0100), UInt16(0x10000 - 1254), "timer 0 reload")
        XCTAssertEqual(gba.debugRead16(0x0400_0088) & 0xC000, 0x4000, "8-bit DA")
        XCTAssertEqual(gba.bus.load32(player + 0x34), HLEBios.soundIdent, "player opened")
        XCTAssertEqual(gba.bus.load32(soundInfo + 0x20), HLEBios.mplayMainAddress)
    }

    /// Main calls the game's CGB routine every frame and leaves the game's registers intact.
    func testMainCallsGameCallback() throws {
        let gba = try makeDriverGBA(startSong: false) { _ in [] }
        for _ in 0..<12 { gba.runFrame() }
        let calls = gba.bus.load32(callbackCount)
        XCTAssertGreaterThanOrEqual(calls, 10)
        XCTAssertEqual(gba.cpu.r[4] & 0xFF, 0x5A)
        XCTAssertEqual(gba.cpu.r[4] >> 8, calls, "the loop ran once per callback")
        XCTAssertEqual(gba.cpu.mode, CPUMode.system.rawValue)
    }

    /// One Direct Sound channel playing a square wave at half its recorded rate: the mixer
    /// applies volume per side and steps through the sample by frequency.
    func testMixesDirectSoundChannel() throws {
        var waveAddress: UInt32 = 0
        let gba = try makeDriverGBA(startSong: false) { base in waveAddress = base; return self.squareWave() }
        gba.runFrame(); gba.runFrame()

        let ch = soundInfo + 0x50
        gba.bus.store8(ch + 0x02, 255)             // right volume
        gba.bus.store8(ch + 0x03, 128)             // left volume
        gba.bus.store32(ch + 0x04, 0xFF_FF_00_FF)  // attack 255, decay 0, sustain 255, release 255
        gba.bus.store32(ch + 0x18, 0)
        gba.bus.store32(ch + 0x20, 13379 / 2)      // frequency
        gba.bus.store32(ch + 0x24, waveAddress)
        gba.bus.store8(ch, 0x80)                   // start

        _ = drain(gba)
        for _ in 0..<10 { gba.runFrame() }
        XCTAssertEqual(gba.bus.load8(ch) & 0x13, 0x11, "looping, envelope in sustain")
        XCTAssertEqual(gba.bus.load8(ch + 0x09), 255, "envelope level")

        let buffer = soundInfo + 0x350
        let right = (0..<1568).map { s8(gba, buffer + UInt32($0)) }
        let left = (0..<1568).map { s8(gba, buffer + 1584 + UInt32($0)) }
        XCTAssertEqual(right.max(), 63)
        XCTAssertEqual(right.min(), -64)
        XCTAssertEqual(left.max(), 31)
        XCTAssertEqual(left.min(), -32)
        // At half speed each 32-sample period lasts 64 output samples: two sign changes.
        let changes = zip(right, right.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        XCTAssertEqual(Double(changes), 1568.0 / 32, accuracy: 3)

        let out = drain(gba)
        XCTAssertGreaterThan(out.map(abs).max() ?? 0, 0.1, "the DMA plays the buffer")
    }

    /// A tiny song: tempo 150 (one tick per frame), voice 0, volume, a 4-tick note, an 8-tick
    /// wait, then the end.
    func testPlaysSongThroughMusicPlayer() throws {
        let gba = try makeDriverGBA(startSong: true) { base in
            var data = self.pad(self.squareWave(), to: 0x40)
            // Voice 0: Direct Sound, key 60, the wave; attack 255, decay 0, sustain 255, release 0.
            data += [0, 60, 0, 0] + self.le32(base) + [255, 0, 255, 0]
            data = self.pad(data, to: 0x50)
            data += [0xBB, 75, 0xBD, 0, 0xBE, 127, 0xD3, 60, 127, 0x88, 0xB1]
            data = self.pad(data, to: 0x60)
            data += [1, 0, 0, 0] + self.le32(base + 0x40) + self.le32(base + 0x50)
            return data
        }
        let ch = soundInfo + 0x50
        var sounding = 0
        for _ in 0..<20 {
            gba.runFrame()
            if gba.bus.load8(ch) != 0 {
                sounding += 1
                XCTAssertEqual(gba.bus.load8(ch + 0x11), 60, "key")
                XCTAssertEqual(gba.bus.load32(ch + 0x20), 13379, "middle C plays the sample at its own rate")
                XCTAssertGreaterThan(gba.bus.load8(ch + 0x02), 0, "volume")
            }
        }
        XCTAssertEqual(sounding, 4, "the note lasts its gate time")
        XCTAssertEqual(gba.bus.load32(player + 0x04), 0x8000_0000, "player paused after the end")
        XCTAssertEqual(gba.bus.load8(tracks), 0, "track finished")
        XCTAssertEqual(gba.bus.load32(player + 0x0C), 10, "ticks until the player found no tracks left")
    }

    /// SoundGetJumpList hands out BIOS functions games call with (player, track).
    func testJumpListFunctionsRunFromGameCode() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =0x03004000
            swi #0x2A0000
            ldr r5, =0x03004100        @ track
            ldr r6, =0x03004200        @ its commands
            mov r1, #0x55
            strb r1, [r6]
            str r6, [r5, #0x40]
            ldr r0, =0x03004300        @ player
            mov r1, r5
            ldr r3, =0x03004000
            ldr r3, [r3, #13 * 4]      @ ply_vol
            mov lr, pc
            bx r3
            mov r7, #1
            b .
            """)
        runUntilIdle(gba)
        let entries = (0..<36).map { gba.bus.load32(0x0300_4000 + UInt32($0) * 4) }
        XCTAssertTrue(entries.allSatisfy { $0 < 0x4000 }, "BIOS addresses")
        XCTAssertEqual(Set(entries).count, 36)
        XCTAssertEqual(gba.cpu.r[7], 1, "returned to the caller")
        XCTAssertEqual(gba.bus.load8(0x0300_4100 + 0x12), 0x55, "volume set")
        XCTAssertEqual(gba.bus.load8(0x0300_4100) & 3, 3, "volume-change flags")
        XCTAssertEqual(gba.bus.load32(0x0300_4100 + 0x40), 0x0300_4201, "argument consumed")
    }

    private func drain(_ gba: GBA) -> [Float] {
        var l = [Float](repeating: 0, count: 16384), r = l
        let n = gba.audio.pop(left: &l, right: &r, count: 16384)
        return Array(r[0..<n])
    }
}
