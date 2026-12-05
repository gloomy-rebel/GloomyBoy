import XCTest
@testable import GloomyBoyCore

final class ARMTests: XCTestCase {
    func testArithmeticFlags() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =0x7FFFFFFF
            adds r1, r0, #1          @ overflow: N=1 V=1 C=0
            mrs r2, cpsr
            mov r3, #0
            subs r4, r3, #1          @ borrow: C=0, N=1
            mrs r5, cpsr
            mov r6, #5
            subs r7, r6, #5          @ zero, no borrow: Z=1 C=1
            mrs r8, cpsr
            ldr r9, =0xFFFFFFFF
            adds r10, r9, r9         @ carry out: C=1 N=1
            adcs r11, r3, r3         @ 0 + 0 + C = 1
            b .
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertEqual(r[1], 0x8000_0000)
        XCTAssertEqual(r[2] >> 28, 0b1001)
        XCTAssertEqual(r[4], 0xFFFF_FFFF)
        XCTAssertEqual(r[5] >> 28, 0b1000)
        XCTAssertEqual(r[8] >> 28, 0b0110)
        XCTAssertEqual(r[10], 0xFFFF_FFFE)
        XCTAssertEqual(r[11], 1)
    }

    func testBarrelShifter() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =0x80000001
            movs r1, r0, lsr #32     @ 0, C = bit 31
            mrs r2, cpsr
            movs r3, r0, asr #32     @ all ones
            mov r4, #0
            msr cpsr_f, r4           @ clear flags
            movs r5, r0, rrx         @ 0x40000000, C = 1
            mrs r6, cpsr
            mov r7, #33
            mov r8, r0, lsl r7       @ register shift >= 32 -> 0
            mov r9, #4
            mov r10, r0, ror r9      @ 0x18000000
            b .
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertEqual(r[1], 0)
        XCTAssertEqual((r[2] >> 29) & 1, 1)
        XCTAssertEqual(r[3], 0xFFFF_FFFF)
        XCTAssertEqual(r[5], 0x4000_0000)
        XCTAssertEqual((r[6] >> 29) & 1, 1)
        XCTAssertEqual(r[8], 0)
        XCTAssertEqual(r[10], 0x1800_0000)
    }

    func testLoadsAndStores() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =0x03000000
            ldr r1, =0x11223344
            str r1, [r0]
            ldr r2, [r0, #1]         @ unaligned: rotated 0x44112233
            ldrh r3, [r0, #2]        @ 0x1122
            ldrsb r4, [r0, #3]       @ 0x11 sign-extended
            ldr r5, =0x0000FF80
            strh r5, [r0, #4]
            ldrsh r6, [r0, #4]       @ 0xFFFFFF80
            ldrsh r7, [r0, #5]       @ odd: byte 0xFF sign-extended
            strb r1, [r0, #8]!       @ pre-index with writeback
            ldrb r8, [r0], #4        @ post-index
            b .
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertEqual(r[2], 0x4411_2233)
        XCTAssertEqual(r[3], 0x1122)
        XCTAssertEqual(r[4], 0x11)
        XCTAssertEqual(r[6], 0xFFFF_FF80)
        XCTAssertEqual(r[7], 0xFFFF_FFFF)
        XCTAssertEqual(r[8], 0x44)
        XCTAssertEqual(r[0], 0x0300_000C)
    }

    func testBlockTransfer() throws {
        let gba = try makeGBA("""
            .arm
            ldr sp, =0x03001000
            mov r1, #1
            mov r2, #2
            mov r3, #3
            stmfd sp!, {r1-r3}
            mov r1, #0
            mov r2, #0
            mov r3, #0
            ldmfd sp!, {r1-r3}
            ldr r4, =0x03002000
            mov r5, r4
            stmia r5!, {r4, r5}      @ r5 not first: stores the updated base
            ldr r6, [r4, #4]
            b .
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertEqual([r[1], r[2], r[3]], [1, 2, 3])
        XCTAssertEqual(r[13], 0x0300_1000)
        XCTAssertEqual(r[5], 0x0300_2008)
        XCTAssertEqual(r[6], 0x0300_2008)
    }

    func testMultiply() throws {
        let gba = try makeGBA("""
            .arm
            ldr r0, =-3
            mov r1, #7
            mul r2, r0, r1
            smull r3, r4, r0, r1     @ -21 as 64-bit
            umull r5, r6, r0, r1
            mov r7, #10
            mla r8, r1, r1, r7       @ 59
            b .
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertEqual(r[2], UInt32(bitPattern: -21))
        XCTAssertEqual(r[3], UInt32(bitPattern: -21))
        XCTAssertEqual(r[4], 0xFFFF_FFFF)
        XCTAssertEqual(r[5], UInt32(bitPattern: -21))
        XCTAssertEqual(r[6], 6)
        XCTAssertEqual(r[8], 59)
    }

    func testModeSwitchBanksRegisters() throws {
        let gba = try makeGBA("""
            .arm
            mov r0, #0x12            @ IRQ mode
            msr cpsr_c, r0
            ldr sp, =0x03000100
            mov r0, #0x1F            @ back to system
            msr cpsr_c, r0
            mov r1, sp
            mrs r2, cpsr
            b .
            """)
        runUntilIdle(gba)
        XCTAssertEqual(gba.regs[1], 0x0300_7F00)
        XCTAssertEqual(gba.regs[2] & 0x1F, 0x1F)
        XCTAssertEqual(gba.cpu.bankR13[2], 0x0300_0100)
    }
}

final class ThumbTests: XCTestCase {
    func testThumbProgram() throws {
        let gba = try makeGBA("""
            .arm
            adr r0, entry + 1
            bx r0
            .thumb
            entry:
            movs r0, #5
            bl double                @ long branch with link
            movs r2, #1
            negs r3, r2              @ -1
            movs r4, #0x80
            movs r5, #4
            rors r4, r5              @ 0x08
            ldr r6, =0x03000000
            push {r0, r4}
            pop {r1, r7}
            mov r8, r6               @ hi register move
            add r8, r8
            b .
            double:
            adds r0, r0, r0
            bx lr
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertTrue(gba.cpu.thumb)
        XCTAssertEqual(r[0], 10)
        XCTAssertEqual(r[1], 10)
        XCTAssertEqual(r[3], 0xFFFF_FFFF)
        XCTAssertEqual(r[4], 0x08)
        XCTAssertEqual(r[7], 0x08)
        XCTAssertEqual(r[8], 0x0600_0000)
    }

    func testThumbLoadStore() throws {
        let gba = try makeGBA("""
            .arm
            adr r0, entry + 1
            bx r0
            .thumb
            entry:
            ldr r0, =0x03000000
            ldr r1, =0xCAFEBABE
            str r1, [r0, #4]
            ldrh r2, [r0, #6]        @ 0xCAFE
            movs r3, #5
            ldrsb r4, [r0, r3]       @ 0xBA sign-extended
            ldmia r0!, {r5, r6}
            b .
            """)
        runUntilIdle(gba)
        let r = gba.regs
        XCTAssertEqual(r[2], 0xCAFE)
        XCTAssertEqual(r[4], 0xFFFF_FFBA)
        XCTAssertEqual(r[6], 0xCAFE_BABE)
        XCTAssertEqual(r[0], 0x0300_0008)
    }
}
