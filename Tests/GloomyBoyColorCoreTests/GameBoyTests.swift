import XCTest
@testable import GloomyBoyColorCore
import GloomyBoyCore

/// Builds a 32 KB cartridge whose code starts at 0x150, and runs it.
private func makeROM(_ program: [UInt8], type: UInt8 = 0, size: UInt8 = 0, cgb: UInt8 = 0, banks: Int = 2) -> [UInt8] {
    var rom = [UInt8](repeating: 0, count: 0x4000 * banks)
    rom[0x100] = 0xC3; rom[0x101] = 0x50; rom[0x102] = 0x01          // jp 0x0150
    rom[0x143] = cgb; rom[0x147] = type; rom[0x148] = size
    for (i, b) in program.enumerated() { rom[0x150 + i] = b }
    return rom
}

private func makeGB(_ program: [UInt8], cgb: UInt8 = 0) throws -> GameBoy {
    GameBoy(cartridge: try GBCartridge(data: makeROM(program, cgb: cgb)))
}

final class GameBoyTests: XCTestCase {
    private func run(_ gb: GameBoy, steps: Int) {
        for _ in 0..<steps { gb.bus.tick(gb.cpu.step()) }
    }

    func testLoadAndArithmeticFlags() throws {
        // ld a,0x0F ; add a,0x01 ; ld b,a ; halt-loop
        let gb = try makeGB([0x3E, 0x0F, 0xC6, 0x01, 0x47, 0x18, 0xFE])
        run(gb, steps: 4)
        XCTAssertEqual(gb.cpu.bc >> 8, 0x10)
        XCTAssertEqual(gb.cpu.af & 0x20, 0x20, "half carry")
        XCTAssertEqual(gb.cpu.af & 0x80, 0, "not zero")
    }

    func testDAA() throws {
        // ld a,0x45 ; add a,0x38 ; daa  -> 0x83
        let gb = try makeGB([0x3E, 0x45, 0xC6, 0x38, 0x27, 0x18, 0xFE])
        run(gb, steps: 4)
        XCTAssertEqual(gb.cpu.af >> 8, 0x83)
    }

    func testCallRetAndStack() throws {
        // call 0x0160 ; jr $ ... at 0x160: ld a,0x42 ; ret
        var p = [UInt8](repeating: 0, count: 0x20)
        p[0] = 0xCD; p[1] = 0x60; p[2] = 0x01; p[3] = 0x18; p[4] = 0xFE
        p[0x10] = 0x3E; p[0x11] = 0x42; p[0x12] = 0xC9
        let gb = try makeGB(p)
        run(gb, steps: 5)
        XCTAssertEqual(gb.cpu.af >> 8, 0x42)
        XCTAssertEqual(gb.cpu.sp, 0xFFFE)
    }

    func testCBBitAndRotate() throws {
        // ld b,0x81 ; rlc b ; bit 1,b
        let gb = try makeGB([0x06, 0x81, 0xCB, 0x00, 0xCB, 0x48, 0x18, 0xFE])
        run(gb, steps: 3)
        XCTAssertEqual(gb.cpu.bc >> 8, 0x03)
        XCTAssertEqual(gb.cpu.af & 0x80, 0, "bit 1 is set so Z is clear")
    }

    func testTimerDividerAdvances() throws {
        let gb = try makeGB([0x18, 0xFE])
        let before = gb.peek(0xFF04)
        for _ in 0..<4 { gb.runFrame() }
        XCTAssertNotEqual(gb.peek(0xFF04), before)
    }

    func testVBlankInterruptJumpsToVector() throws {
        // ei ; enable vblank ; loop. Handler at 0x40 sets a register via jp.
        var rom = makeROM([0xFB, 0x3E, 0x01, 0xE0, 0xFF, 0x18, 0xFE])
        rom[0x40] = 0x3E; rom[0x41] = 0x99; rom[0x42] = 0x18; rom[0x43] = 0xFE
        let gb = GameBoy(cartridge: try GBCartridge(data: rom))
        gb.runFrame(); gb.runFrame()
        XCTAssertEqual(gb.cpu.af >> 8, 0x99)
    }

    func testFrameIsOneFrameOfDots() throws {
        let gb = try makeGB([0x18, 0xFE])
        gb.runFrame(); gb.runFrame()
        XCTAssertEqual(gb.frameCount, 2)
        XCTAssertEqual(GBPPU.dotsPerFrame, 70224)
    }

    func testWorkRAMBankingOnColor() throws {
        // Color flag set: write bank 2 and bank 3 at 0xD000 and read them back.
        let program: [UInt8] = [
            0x3E, 0x02, 0xE0, 0x70, 0x3E, 0xAA, 0xEA, 0x00, 0xD0,
            0x3E, 0x03, 0xE0, 0x70, 0x3E, 0xBB, 0xEA, 0x00, 0xD0,
            0x18, 0xFE,
        ]
        let gb = try makeGB(program, cgb: 0x80)
        XCTAssertTrue(gb.isColor)
        run(gb, steps: 12)
        XCTAssertEqual(gb.peek(0xD000), 0xBB)
        gb.bus.write(0xFF70, 2)
        XCTAssertEqual(gb.peek(0xD000), 0xAA)
    }

    func testOriginalGameRunsInOriginalMode() throws {
        XCTAssertFalse(try makeGB([0x18, 0xFE]).isColor)
    }

    func testOAMDMACopies() throws {
        let gb = try makeGB([0x18, 0xFE])
        for i in 0..<160 { gb.bus.write(0xC000 + UInt16(i), UInt8(i)) }
        gb.bus.write(0xFF46, 0xC0)
        gb.runFrame()
        XCTAssertEqual(gb.bus.oam[5], 5)
        XCTAssertEqual(gb.bus.oam[159], 159)
    }

    func testSaveStateRoundTrip() throws {
        let gb = try makeGB([0x3C, 0x18, 0xFD])
        for _ in 0..<5 { gb.runFrame() }
        let state = gb.saveState()
        let regs = gb.registers
        for _ in 0..<5 { gb.runFrame() }
        try gb.loadState(state)
        XCTAssertEqual(gb.registers, regs)
        XCTAssertEqual(gb.saveState(), state)
    }

    func testSaveStateRejectsOtherGame() throws {
        let a = try makeGB([0x18, 0xFE]), b = try makeGB([0x00, 0x18, 0xFD])
        XCTAssertThrowsError(try b.loadState(a.saveState()))
    }

    func testGameSharkParsing() throws {
        let code = try GameSharkCode("01FF16D0")
        XCTAssertEqual(code.value, 0xFF)
        XCTAssertEqual(code.address, 0xD016)
        XCTAssertThrowsError(try GameSharkCode("nonsense"))
        let gb = try makeGB([0x18, 0xFE])
        gb.cheats = [try GameSharkCode("01420 0C0".replacingOccurrences(of: " ", with: "") )]
        gb.runFrame()
        XCTAssertEqual(gb.peek(0xC000), 0x42)
    }
}

final class CartridgeTests: XCTestCase {
    func testMBC1SwitchesROMBank() throws {
        var rom = makeROM([0x18, 0xFE], type: 1, size: 1, banks: 4)
        rom[0x4000] = 0x11; rom[0x8000] = 0x22; rom[0xC000] = 0x33
        let cart = try GBCartridge(data: rom)
        XCTAssertEqual(cart.readROM(0x4000), 0x11)
        cart.writeControl(0x2000, 2)
        XCTAssertEqual(cart.readROM(0x4000), 0x22)
        cart.writeControl(0x2000, 3)
        XCTAssertEqual(cart.readROM(0x4000), 0x33)
    }

    func testMBC5NineBitBank() throws {
        var rom = makeROM([0x18, 0xFE], type: 0x19, size: 1, banks: 4)
        rom[0x8000] = 0x77
        let cart = try GBCartridge(data: rom)
        cart.writeControl(0x2000, 2)
        XCTAssertEqual(cart.readROM(0x4000), 0x77)
    }

    func testBatteryRAMRoundTrip() throws {
        var rom = makeROM([0x18, 0xFE], type: 3, size: 0)
        rom[0x149] = 2
        let cart = try GBCartridge(data: rom)
        cart.writeControl(0x0000, 0x0A)
        cart.writeRAM(0xA000, 0x5A)
        XCTAssertEqual(cart.readRAM(0xA000), 0x5A)
        XCTAssertTrue(cart.hasBattery)
        XCTAssertEqual(cart.ram[0], 0x5A)
    }

    func testMBC3ClockLatch() throws {
        var rom = makeROM([0x18, 0xFE], type: 0x10, size: 0)
        rom[0x149] = 2
        let cart = try GBCartridge(data: rom)
        var now = Date(timeIntervalSince1970: 1_000_000)
        cart.clock?.now = { now }
        cart.clock?.write(register: 0x08, 0)
        now.addTimeInterval(75)
        cart.writeControl(0x0000, 0x0A)
        cart.writeControl(0x4000, 0x08)
        cart.writeControl(0x6000, 0); cart.writeControl(0x6000, 1)
        XCTAssertEqual(cart.readRAM(0xA000), 15, "75 s is 1 minute 15 s")
    }

    func testBadHeaderRejectedWhenTooSmall() {
        XCTAssertThrowsError(try GBCartridge(data: [UInt8](repeating: 0, count: 0x100)))
    }
}
