import XCTest
@testable import GloomyBoyCore

final class InterruptTests: XCTestCase {
    /// VBlank IRQ through the HLE BIOS dispatcher, with VBlankIntrWait in a loop.
    func testVBlankIntrWaitCountsFrames() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =0x03007FFC
            adr r1, handler
            str r1, [r0]             @ user IRQ handler
            mov r0, #0x04000000
            mov r1, #8
            strh r1, [r0, #4]        @ DISPSTAT: VBlank IRQ enable
            mov r1, #1
            ldr r2, =0x200
            strh r1, [r0, r2]        @ IE = VBlank
            mov r4, #0
            loop:
            swi #0x050000            @ VBlankIntrWait
            add r4, r4, #1
            b loop
            handler:
            mov r0, #0x04000000
            ldr r1, =0x202
            mov r2, #1
            strh r2, [r0, r1]        @ acknowledge IF
            ldr r1, =0x03007FF8
            ldrh r3, [r1]
            orr r3, r3, #1
            strh r3, [r1]            @ tell the BIOS
            bx lr
            """)
        for _ in 0..<10 { gba.runFrame() }
        // Each runFrame ends at VBlank start, so 10 frames give 9 or 10 completed waits.
        XCTAssertTrue((9...10).contains(gba.cpu.r[4]), "count \(gba.cpu.r[4])")
    }

    func testTimerOverflowIRQ() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =0x03007FFC
            adr r1, handler
            str r1, [r0]
            mov r0, #0x04000000
            ldr r1, =0x200
            mov r2, #8               @ timer 0
            strh r2, [r0, r1]
            add r1, r1, #8
            mov r2, #1
            strh r2, [r0, r1]        @ IME
            add r3, r0, #0x100
            ldr r2, =0xFF00
            strh r2, [r3]            @ reload: overflow every 256 cycles
            mov r2, #0xC0
            strh r2, [r3, #2]        @ enable + IRQ
            mov r5, #0
            mov r6, #0x1F
            msr cpsr_c, r6           @ IRQs on
            wait:
            cmp r5, #100
            blt wait
            mov r6, #0x9F
            msr cpsr_c, r6           @ IRQs off
            b .
            handler:
            mov r0, #0x04000000
            add r0, r0, #0x200
            mov r1, #8
            strh r1, [r0, #2]
            add r5, r5, #1
            bx lr
            """)
        runUntilIdle(gba, frames: 5)
        XCTAssertTrue((100...101).contains(gba.cpu.r[5]), "count \(gba.cpu.r[5])")
    }
}

final class DMATests: XCTestCase {
    func testImmediateDMACopy() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =0x03000000
            ldr r1, =0x12345678
            str r1, [r0]
            ldr r1, =0x9ABCDEF0
            str r1, [r0, #4]
            mov r2, #0x04000000
            add r2, r2, #0xD4        @ DMA3
            str r0, [r2]             @ source
            ldr r1, =0x02000000
            str r1, [r2, #4]         @ dest
            ldr r1, =0x84000002      @ enable, 32-bit, 2 units
            str r1, [r2, #8]
            b .
            """)
        runUntilIdle(gba)
        XCTAssertEqual(gba.bus.load32(0x0200_0000), 0x1234_5678)
        XCTAssertEqual(gba.bus.load32(0x0200_0004), 0x9ABC_DEF0)
        XCTAssertEqual(gba.bus.load16(0x0400_00DE) & 0x8000, 0, "enable bit clears after a one-shot transfer")
    }
}

final class BIOSTests: XCTestCase {
    func testDivSqrtArcTan() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =-100
            mov r1, #7
            swi #0x060000
            mov r4, r0
            mov r5, r1
            mov r6, r3
            ldr r0, =1000000
            swi #0x080000
            mov r7, r0
            mov r0, #0
            mov r1, #1
            swi #0x0A0000            @ ArcTan2(0, 1) = 0x4000
            mov r8, r0
            b .
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertEqual(Int32(bitPattern: r[4]), -14)
        XCTAssertEqual(Int32(bitPattern: r[5]), -2)
        XCTAssertEqual(r[6], 14)
        XCTAssertEqual(r[7], 1000)
        XCTAssertEqual(r[8], 0x4000)
    }

    func testLZ77AndCpuSet() throws {
        // LZ77: header (size 12), flags 0b0100_0000: literal 'A', then a back-reference
        // of length 3+8 = 11 at displacement 1 -> "AAAAAAAAAAAA".
        let lz: [UInt8] = [0x10, 12, 0, 0, 0x40, 0x41, 0x80, 0x00]
        let gba = try makeGBA("""
            .arm
            adr r0, data
            ldr r1, =0x02000000
            swi #0x110000            @ LZ77UnCompWram
            adr r0, fillvalue
            ldr r1, =0x03000100
            ldr r2, =0x01000004      @ fill, 16-bit, 4 units
            swi #0x0B0000            @ CpuSet
            b .
            .align 2
            fillvalue:
            .hword 0xBEEF
            .hword 0
            .pool
            .align 2
            data:
            """, rom: lz)
        runUntilIdle(gba)
        for i in 0..<12 { XCTAssertEqual(gba.bus.load8(0x0200_0000 + UInt32(i)), 0x41) }
        for i in 0..<4 { XCTAssertEqual(gba.bus.load16(0x0300_0100 + UInt32(i * 2)), 0xBEEF) }
        XCTAssertEqual(gba.bus.load16(0x0300_0108), 0)
    }

    func testBIOSReadsAreProtected() throws {
        let gba = try makeGBA("""
            .arm
            mov r0, #0
            ldr r1, [r0]             @ reading BIOS from ROM code returns the latched opcode
            b .
            """)
        runUntilIdle(gba)
        XCTAssertEqual(gba.cpu.r[1], 0xE129_F000)
    }
}

final class SaveMemoryTests: XCTestCase {
    private func rom(with marker: String) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 0x200)
        data.replaceSubrange(0x100..<0x100 + marker.utf8.count, with: Array(marker.utf8))
        return data
    }

    func testDetectsSaveType() throws {
        XCTAssertEqual(try Cartridge(data: rom(with: "EEPROM_V124")).backupType, .eeprom)
        XCTAssertEqual(try Cartridge(data: rom(with: "SRAM_V113")).backupType, .sram)
        XCTAssertEqual(try Cartridge(data: rom(with: "FLASH_V126")).backupType, .flash64)
        XCTAssertEqual(try Cartridge(data: rom(with: "FLASH512_V131")).backupType, .flash64)
        XCTAssertEqual(try Cartridge(data: rom(with: "FLASH1M_V103")).backupType, .flash128)
    }

    func testFlashCommands() {
        let f = Flash(large: true)
        func cmd(_ c: UInt8) { f.write8(0x5555, 0xAA); f.write8(0x2AAA, 0x55); f.write8(0x5555, c) }
        cmd(0x90)
        XCTAssertEqual(f.read8(0), 0x62)
        XCTAssertEqual(f.read8(1), 0x13)
        cmd(0xF0)
        cmd(0xA0); f.write8(0x1234, 0x42)
        XCTAssertEqual(f.read8(0x1234), 0x42)
        cmd(0xB0); f.write8(0, 1)                // bank 1
        cmd(0xA0); f.write8(0x10, 0x99)
        XCTAssertEqual(f.bytes[0x10010], 0x99)
        cmd(0x80); f.write8(0x5555, 0xAA); f.write8(0x2AAA, 0x55); f.write8(0x0000, 0x30)
        XCTAssertEqual(f.bytes[0x10010], 0xFF, "sector erase")
        XCTAssertTrue(f.dirty)
    }

    func testEEPROMWriteThenRead() {
        let e = EEPROM()
        e.addressBits = 6
        let block = 3
        let value: UInt64 = 0x0123_4567_89AB_CDEF
        // Write: 10, address, 64 data bits, stop bit.
        for b in [1, 0] { e.writeBit(UInt16(b)) }
        for i in (0..<6).reversed() { e.writeBit(UInt16((block >> i) & 1)) }
        for i in (0..<64).reversed() { e.writeBit(UInt16((value >> UInt64(i)) & 1)) }
        e.writeBit(0)
        XCTAssertEqual(e.readBit(), 1, "ready")
        // Read: 11, address, stop bit, then 4 dummy bits and 64 data bits.
        for b in [1, 1] { e.writeBit(UInt16(b)) }
        for i in (0..<6).reversed() { e.writeBit(UInt16((block >> i) & 1)) }
        e.writeBit(0)
        for _ in 0..<4 { XCTAssertEqual(e.readBit(), 0) }
        var read: UInt64 = 0
        for _ in 0..<64 { read = read << 1 | UInt64(e.readBit()) }
        XCTAssertEqual(read, value)
        XCTAssertEqual(e.saveData.count, 512)
    }
}

final class SaveStateTests: XCTestCase {
    func testRoundTripIsDeterministic() throws {
        let gba = try makeGBA("""
            .arm
            mov r0, #0x04000000
            ldr r1, =0x0403
            strh r1, [r0]
            mov r2, #0x06000000
            mov r3, #0
            loop:
            strh r3, [r2], #2
            add r3, r3, #3
            ldr r4, =0x06012C00
            cmp r2, r4
            moveq r2, #0x06000000
            b loop
            """)
        for _ in 0..<3 { gba.runFrame() }
        let state = gba.saveState()
        for _ in 0..<5 { gba.runFrame() }
        let expected = Array(UnsafeBufferPointer(start: gba.framebuffer, count: 240 * 160))
        let expectedRegs = gba.regs

        try gba.loadState(state)
        for _ in 0..<5 { gba.runFrame() }
        XCTAssertEqual(Array(UnsafeBufferPointer(start: gba.framebuffer, count: 240 * 160)), expected)
        XCTAssertEqual(gba.regs, expectedRegs)
    }

    func testRejectsOtherGames() throws {
        let a = try makeGBA(".arm\nb .")
        let b = try makeGBA(".arm\nmov r0, #1\nb .")
        XCTAssertThrowsError(try b.loadState(a.saveState()))
    }
}

final class PPUTests: XCTestCase {
    /// Mode 0: one 4bpp tile on BG0 plus a 256-color sprite, with sprite priority over the BG.
    func testTileAndSpriteRendering() throws {
        let gba = try makeGBA("""
            .arm
            mov r0, #0x05000000
            ldr r1, =0x7C00          @ BG palette 1 = blue
            strh r1, [r0, #2]
            add r0, r0, #0x200
            ldr r1, =0x03E0          @ OBJ palette 1 = green
            strh r1, [r0, #2]
            @ BG tile 1 (char base 0): all pixels color 1
            ldr r0, =0x06000020
            ldr r1, =0x11111111
            mov r2, #8
            1:  str r1, [r0], #4
            subs r2, r2, #1
            bne 1b
            @ screen block 8 (0x4000): entry 0 = tile 1
            ldr r0, =0x06004000
            mov r1, #1
            strh r1, [r0]
            @ OBJ tile 0 (0x10000) in 4bpp: color 1
            ldr r0, =0x06010000
            ldr r1, =0x11111111
            mov r2, #8
            2:  str r1, [r0], #4
            subs r2, r2, #1
            bne 2b
            @ OAM 0: y=4, x=4, 8x8, tile 0
            mov r0, #0x07000000
            mov r1, #4
            strh r1, [r0]
            strh r1, [r0, #2]
            mov r1, #0
            strh r1, [r0, #4]
            @ hide the other sprites
            ldr r1, =0x0200
            mov r2, #127
            3:  add r0, r0, #8
            strh r1, [r0]
            subs r2, r2, #1
            bne 3b
            mov r0, #0x04000000
            ldr r1, =0x0800          @ BG0CNT: screen base 8
            strh r1, [r0, #8]
            ldr r1, =0x1140          @ mode 0, BG0 + OBJ, 1D mapping
            strh r1, [r0]
            b .
            """)
        runUntilIdle(gba)
        gba.runFrame()
        let fb = gba.framebuffer
        XCTAssertEqual(fb[0] & 0xFFFFFF, 0x0000FF, "BG tile pixel is blue")
        XCTAssertEqual(fb[5 * 240 + 5] & 0xFFFFFF, 0x00FF00, "sprite pixel is green")
        XCTAssertEqual(fb[20 * 240 + 20] & 0xFFFFFF, 0x000000, "backdrop is black")
    }

    /// A screen of backdrop color with brightness effect `bldcnt` at level 8, enabled only
    /// outside window 0, which covers the left half. Returns a left and a right pixel.
    private func renderBrightness(backdrop: UInt16, bldcnt: UInt16) throws -> (left: UInt32, right: UInt32) {
        let gba = try makeGBA("""
            .arm
            mov r0, #0x05000000
            ldr r1, =\(backdrop)
            strh r1, [r0]
            mov r0, #0x04000000
            mov r1, #120
            strh r1, [r0, #0x40]     @ WIN0H: x 0-119
            mov r1, #160
            strh r1, [r0, #0x44]     @ WIN0V: every line
            mov r1, #0
            strh r1, [r0, #0x48]     @ WININ: no effects
            mov r1, #0x20
            strh r1, [r0, #0x4A]     @ WINOUT: effects
            ldr r1, =\(bldcnt)
            strh r1, [r0, #0x50]
            mov r1, #8
            strh r1, [r0, #0x54]     @ BLDY: 8/16
            ldr r1, =0x2000          @ mode 0, window 0 on, no layers
            strh r1, [r0]
            b .
            """)
        runUntilIdle(gba)
        gba.runFrame()
        return (gba.framebuffer[80 * 240 + 60] & 0xFFFFFF, gba.framebuffer[80 * 240 + 180] & 0xFFFFFF)
    }

    /// Partial fades through BLDY, used for example by Pokémon Emerald's main menu to dim
    /// the options that aren't selected.
    func testBrightnessEffectsAtPartialLevels() throws {
        let darkened = try renderBrightness(backdrop: 0x7FFF, bldcnt: 0xE0) // backdrop, darken
        XCTAssertEqual(darkened.left, 0xFFFFFF, "no effect inside the window")
        XCTAssertEqual(darkened.right, 0x848484, "white darkened by 8/16 is 5-bit 16")

        let brightened = try renderBrightness(backdrop: 0x0000, bldcnt: 0xA0) // backdrop, brighten
        XCTAssertEqual(brightened.left, 0x000000)
        XCTAssertEqual(brightened.right, 0x7B7B7B, "black brightened by 8/16 is 5-bit 15")
    }
}
