import XCTest
@testable import GloomyBoyCore

final class AudioTests: XCTestCase {
    private func drain(_ gba: GBA) -> [Float] {
        var l = [Float](repeating: 0, count: 8192), r = l
        let n = gba.audio.pop(left: &l, right: &r, count: 8192)
        return Array(l[0..<n])
    }

    func testSquareChannelProducesTone() throws {
        let gba = try makeGBA("""
            .arm
            mov r0, #0x04000000
            mov r1, #0x80
            strh r1, [r0, #0x84]     @ master enable
            ldr r1, =0x2277
            strh r1, [r0, #0x80]     @ ch2 left+right, full volume
            mov r1, #2
            strh r1, [r0, #0x82]     @ PSG 100%
            ldr r1, =0xF080
            strh r1, [r0, #0x68]     @ volume 15, 50% duty
            ldr r1, =0x8000 | 1750
            strh r1, [r0, #0x6C]     @ trigger
            b .
            """)
        gba.runFrame(); gba.runFrame()
        let samples = drain(gba)
        XCTAssertGreaterThan(samples.count, 800)
        XCTAssertGreaterThan(samples.max()!, 0.1)
        XCTAssertLessThan(samples.min()!, -0.1)
        XCTAssertEqual(gba.bus.ioRead16(0x0400_0084) & 0x0F, 0x02, "channel 2 reports active")
    }

    /// Timer 0 clocks FIFO A; DMA1 refills it from ROM in sound FIFO mode.
    func testDirectSoundFIFOWithDMA() throws {
        let samples = [UInt8](repeating: 0x60, count: 4096) // +96 signed
        let gba = try makeGBA("""
            .arm
            mov r0, #0x04000000
            mov r1, #0x80
            strh r1, [r0, #0x84]
            ldr r1, =0x0B04          @ FIFO A: 100%, both sides, timer 0, reset
            strh r1, [r0, #0x82]
            add r2, r0, #0xBC        @ DMA1
            adr r1, data
            str r1, [r2]
            ldr r1, =0x040000A0
            str r1, [r2, #4]
            ldr r1, =0xB6400000      @ enable, special timing, repeat, 32-bit, dest fixed
            str r1, [r2, #8]
            add r2, r0, #0x100
            ldr r1, =0xFC00          @ ~16 kHz sample rate
            strh r1, [r2]
            mov r1, #0x80
            strh r1, [r2, #2]
            b .
            .pool
            .align 2
            data:
            """, rom: samples)
        gba.runFrame(); gba.runFrame()
        let out = drain(gba)
        XCTAssertGreaterThan(out.suffix(500).min()!, 0.3, "FIFO keeps playing the positive sample")
    }
}

final class BIOSImageTests: XCTestCase {
    /// With a BIOS image, SWI enters the BIOS through the 0x08 vector in supervisor mode.
    func testSWIUsesBIOSVector() throws {
        var bios = [UInt8](repeating: 0, count: 0x4000)
        func put(_ addr: Int, _ word: UInt32) { for i in 0..<4 { bios[addr + i] = UInt8(truncatingIfNeeded: word >> (i * 8)) } }
        put(0x08, 0xEA00_0000 &+ ((0x100 - 0x10) / 4)) // b 0x100
        put(0x100, 0xE10F_1000)                       // mrs r1, cpsr
        put(0x104, 0xE3A0_0042)                       // mov r0, #0x42
        put(0x108, 0xE1B0_F00E)                       // movs pc, lr
        let code = try Assembler.assemble(".arm\nswi #0x120000\nmov r2, #7\nb .")
        let gba = try GBA(cartridge: Cartridge(data: code), bios: bios, skipBootLogo: true)
        runUntilIdle(gba)
        XCTAssertEqual(gba.cpu.r[0], 0x42)
        XCTAssertEqual(gba.cpu.r[1] & 0x1F, CPUMode.supervisor.rawValue)
        XCTAssertEqual(gba.cpu.r[2], 7, "returned to the instruction after SWI")
        XCTAssertEqual(gba.cpu.mode, CPUMode.system.rawValue)
    }

    func testRejectsWrongSizeBIOS() throws {
        let code = try Assembler.assemble(".arm\nb .")
        XCTAssertThrowsError(try GBA(cartridge: Cartridge(data: code), bios: [0, 1, 2]))
    }
}
