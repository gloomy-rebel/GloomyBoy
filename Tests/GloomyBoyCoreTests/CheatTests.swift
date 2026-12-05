import XCTest
@testable import GloomyBoyCore

final class CheatTests: XCTestCase {
    /// A program that keeps writing 0x1111 to 0x02000000 and otherwise idles in VBlank waits,
    /// so cheat writes must win every frame.
    private func makeIdleGBA() throws -> GBA {
        try makeGBA("""
            .arm
            ldr r0, =0x03007FFC
            adr r1, irq
            str r1, [r0]
            mov r0, #0x04000000
            mov r1, #8
            strh r1, [r0, #4]
            add r2, r0, #0x200
            mov r1, #1
            strh r1, [r2]
            strh r1, [r2, #8]
            ldr r4, =0x02000000
            ldr r5, =0x1111
            loop:
            strh r5, [r4]
            swi #0x050000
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
            """)
    }

    private func gameShark(_ lines: [(UInt32, UInt32)]) -> String {
        lines.map { op1, op2 in
            let (a, b) = CheatCode.encryptGameShark(op1, op2)
            return String(format: "%08X %08X", a, b)
        }.joined(separator: "\n")
    }

    private func actionReplay(_ lines: [(UInt32, UInt32)]) -> String {
        lines.map { op1, op2 in
            let (a, b) = CheatCode.encryptActionReplay(op1, op2)
            return String(format: "%08X %08X", a, b)
        }.joined(separator: "\n")
    }

    private func run(_ gba: GBA, _ codes: [String], frames: Int = 2) throws {
        gba.cheats = try codes.map(CheatCode.init)
        for _ in 0..<frames { gba.runFrame() }
    }

    // MARK: CodeBreaker

    func testCodeBreakerWritesEveryFrame() throws {
        let gba = try makeIdleGBA()
        try run(gba, ["82000000 BEEF", "32000010 0042", "82000020 00F0; 22000020 000F", "62000022 00FF"])
        // The program stores 0x1111 at 0x02000000 after each frame's cheats; check just after them.
        gba.cheats.forEach { $0.apply(gba.bus, pressed: 0) }
        XCTAssertEqual(gba.bus.load16(0x0200_0000), 0xBEEF)
        XCTAssertEqual(gba.bus.load8(0x0200_0010), 0x42)
        XCTAssertEqual(gba.bus.load16(0x0200_0020), 0x00FF, "OR")
        gba.bus.store16(0x0200_0022, 0x1234)
        try run(gba, ["62000022 00FF"], frames: 1)
        XCTAssertEqual(gba.bus.load16(0x0200_0022), 0x0034, "AND")
    }

    func testCodeBreakerAddSlideAndSuperCode() throws {
        let gba = try makeIdleGBA()
        gba.bus.store16(0x0200_0100, 5)
        try run(gba, ["E2000100 0003"], frames: 2)
        XCTAssertEqual(gba.bus.load16(0x0200_0100), 11, "adds once per frame")

        try run(gba, ["42000200 0010\n00020004 0004"], frames: 1)
        XCTAssertEqual((0..<4).map { gba.bus.load16(0x0200_0200 + UInt32($0) * 4) }, [0x10, 0x12, 0x14, 0x16])

        try run(gba, ["52000300 0008\n01020304 0506\n07080000 0000"], frames: 1)
        XCTAssertEqual((0..<8).map { gba.bus.load8(0x0200_0300 + UInt32($0)) }, [1, 2, 3, 4, 5, 6, 7, 8])
    }

    func testCodeBreakerConditions() throws {
        let gba = try makeIdleGBA()
        gba.bus.store16(0x0200_0400, 7)
        let cases: [(String, Bool)] = [("7", true), ("A", false), ("B", true), ("C", false), ("F", true)]
        for (type, expected) in cases {
            gba.bus.store16(0x0200_0402, 0)
            try run(gba, ["\(type)2000400 \(type == "B" ? "0006" : "0007")\n82000402 0001"], frames: 1)
            XCTAssertEqual(gba.bus.load16(0x0200_0402) == 1, expected, "type \(type)")
        }
        // A false condition skips only the next code.
        gba.bus.store32(0x0200_0404, 0)
        try run(gba, ["72000400 0009\n82000404 0001\n82000406 0001"], frames: 1)
        XCTAssertEqual(gba.bus.load16(0x0200_0404), 0)
        XCTAssertEqual(gba.bus.load16(0x0200_0406), 1)
    }

    func testCodeBreakerKeypadCondition() throws {
        let gba = try makeIdleGBA()
        let code = try CheatCode("D0000020 0003\n82000500 0001") // A and B held
        gba.bus.store16(0x0200_0500, 0)
        code.apply(gba.bus, pressed: 0x0001)
        XCTAssertEqual(gba.bus.load16(0x0200_0500), 0, "only A held")
        code.apply(gba.bus, pressed: 0x0003)
        XCTAssertEqual(gba.bus.load16(0x0200_0500), 1)
    }

    func testCodeBreakerParsing() throws {
        let code = try CheatCode("""
            # max money
            0000ABCD 000A
            1001234 5 007F   # master code lines are ignored
            8200 0000 0063
            """)
        XCTAssertEqual(code.format, .codeBreaker)
        XCTAssertEqual(code.ops, [.write16(0x0200_0000, 0x63)])
        XCTAssertThrowsError(try CheatCode("92000000 1234")) {
            XCTAssertEqual($0 as? CheatError, .unsupported(line: 1, what: "An encrypted CodeBreaker code (type 9)"))
        }
        XCTAssertThrowsError(try CheatCode("82000000 0001\nnot a code")) {
            XCTAssertEqual($0 as? CheatError, .badLine(line: 2, text: "not a code"))
        }
        XCTAssertThrowsError(try CheatCode("72000000 0001")) { XCTAssertEqual($0 as? CheatError, .incomplete(line: 1)) }
        XCTAssertThrowsError(try CheatCode("82000000 0001\n12345678 9ABCDEF0")) {
            XCTAssertEqual($0 as? CheatError, .mixedFormats(line: 2))
        }
        XCTAssertThrowsError(try CheatCode(" \n# nothing")) { XCTAssertEqual($0 as? CheatError, .empty) }
    }

    // MARK: GameShark

    func testGameSharkEncryptionRoundTrip() {
        for (a, b) in [(UInt32(0x1200_0000), UInt32(0x0000_1234)), (0xDEAD_BEEF, 0x0123_4567), (0, 0)] {
            let (x, y) = CheatCode.encryptGameShark(a, b)
            let line = CheatCode.decrypt(.init(number: 1, hex: "", words: [x, y]), key: CheatCode.gameSharkKey)
            XCTAssertEqual(line.words, [a, b])
        }
    }

    func testGameSharkWrites() throws {
        let gba = try makeIdleGBA()
        let code = try CheatCode(gameShark([
            (0x0200_0600, 0x0000_00AB),                 // 8-bit
            (0x1200_0602, 0x0000_BEEF),                 // 16-bit
            (0x2200_0604, 0x1234_5678),                 // 32-bit
            (0x3000_0003, 0xCAFE_F00D),                 // group write to three addresses
            (0x0200_0610, 0x0200_0614), (0x0200_0618, 0),
        ]))
        XCTAssertEqual(code.format, .gameShark)
        gba.cheats = [code]
        gba.runFrame()
        XCTAssertEqual(gba.bus.load8(0x0200_0600), 0xAB)
        XCTAssertEqual(gba.bus.load16(0x0200_0602), 0xBEEF)
        XCTAssertEqual(gba.bus.load32(0x0200_0604), 0x1234_5678)
        XCTAssertEqual([0x610, 0x614, 0x618].map { gba.bus.load32(0x0200_0000 + $0) }, [0xCAFE_F00D, 0xCAFE_F00D, 0xCAFE_F00D])
    }

    func testGameSharkConditions() throws {
        let gba = try makeIdleGBA()
        gba.bus.store16(0x0200_0700, 0x55)
        gba.bus.store32(0x0200_0704, 0)
        gba.bus.store32(0x0200_0708, 0)
        gba.cheats = [try CheatCode(gameShark([
            (0xD200_0700, 0x55), (0x1200_0704, 1),      // equal: runs
            (0xD200_0700, 0x66), (0x1200_0706, 1),      // not equal: skipped
            (0xE002_0055, 0x0200_0700),                 // equal: runs the next two
            (0x1200_0708, 1), (0x1200_070A, 1),
        ]))]
        gba.runFrame()
        XCTAssertEqual(gba.bus.load16(0x0200_0704), 1)
        XCTAssertEqual(gba.bus.load16(0x0200_0706), 0)
        XCTAssertEqual(gba.bus.load16(0x0200_0708), 1)
        XCTAssertEqual(gba.bus.load16(0x0200_070A), 1)
    }

    func testGameSharkROMPatchIsUndone() throws {
        let gba = try makeIdleGBA()
        let original = gba.bus.load16(0x0800_0100)
        gba.cheats = [try CheatCode(gameShark([(0x6000_0080, 0x0000_ABCD)]))] // 0x08000000 + 0x80 * 2
        XCTAssertEqual(gba.bus.load16(0x0800_0100), 0xABCD)
        gba.cheats = []
        XCTAssertEqual(gba.bus.load16(0x0800_0100), original)
    }

    func testGameSharkMasterAndUnsupportedCodes() throws {
        XCTAssertEqual(try CheatCode(gameShark([(0xF800_0100, 0x0000_0001), (0x1234_5678, 0x001D_C0DE)])).ops, [],
                       "hook and ID lines are accepted and ignored")
        XCTAssertThrowsError(try CheatCode(gameShark([(0xDEAD_FACE, 0x0000_1234)]))) {
            XCTAssertEqual($0 as? CheatError, .unsupported(line: 1, what: "Changing the GameShark encryption key (DEADFACE)"))
        }
        XCTAssertThrowsError(try CheatCode(gameShark([(0x8212_3456, 0x0000_0001)])))
    }

    // MARK: Action Replay MAX / GameShark v3

    /// A published "infinite Rare Candy in the PC" code for Pokémon Emerald.
    func testActionReplayRareCandyCode() throws {
        let code = try CheatCode("BFF956FA 2F9EC50D")
        XCTAssertEqual(code.format, .actionReplay)
        XCTAssertEqual(code.ops, [.write16(0x0202_5EE0, 0x0044)], "item 0x44 (Rare Candy) into a PC item slot")
    }

    func testActionReplayEncryptionRoundTrip() {
        for (a, b) in [(UInt32(0x0222_5EE0), UInt32(0x44)), (0xDEAD_BEEF, 0x0123_4567)] {
            let (x, y) = CheatCode.encryptActionReplay(a, b)
            XCTAssertEqual(CheatCode.decrypt(.init(number: 1, hex: "", words: [x, y]), key: CheatCode.actionReplayKey).words, [a, b])
        }
    }

    func testActionReplayWrites() throws {
        let gba = try makeIdleGBA()
        gba.bus.store16(0x0200_0830, 10)
        try run(gba, [actionReplay([
            (0x0020_0800, 0x0000_02AB),                 // 8-bit 0xAB, three times
            (0x0220_0810, 0x0001_BEEF),                 // 16-bit 0xBEEF, twice
            (0x0420_0820, 0x1234_5678),                 // 32-bit
            (0x8220_0830, 0x0000_0005),                 // 16-bit add
            (0x0000_0000, 0x8220_0840),                 // 16-bit fill:
            (0x0000_1000, 0x0103_0002),                 //   value 0x1000 +1, 3 times, every 4 bytes
            (0xC700_0050, 0x0000_00C1),                 // I/O: BLDCNT
        ])], frames: 1)
        XCTAssertEqual((0..<4).map { gba.bus.load8(0x0200_0800 + $0) }, [0xAB, 0xAB, 0xAB, 0])
        XCTAssertEqual([gba.bus.load16(0x0200_0810), gba.bus.load16(0x0200_0812), gba.bus.load16(0x0200_0814)], [0xBEEF, 0xBEEF, 0])
        XCTAssertEqual(gba.bus.load32(0x0200_0820), 0x1234_5678)
        XCTAssertEqual(gba.bus.load16(0x0200_0830), 15)
        XCTAssertEqual([0x840, 0x844, 0x848, 0x84C].map { gba.bus.load16(0x0200_0000 + $0) }, [0x1000, 0x1001, 0x1002, 0])
        XCTAssertEqual(gba.bus.load16(0x0400_0050), 0x00C1)
    }

    func testActionReplayConditions() throws {
        let gba = try makeIdleGBA()
        gba.bus.store16(0x0200_0900, 7)
        gba.bus.store16(0x0200_0920, 0xFFFF)
        try run(gba, [
            actionReplay([(0x0A20_0900, 7), (0x0220_0902, 1)]),        // if == 7: next line
            actionReplay([(0x5220_0900, 7), (0x0220_0904, 1), (0x0220_0906, 1), (0x0220_0908, 1)]), // if != 7: next two
            actionReplay([(0xA220_0900, 5), (0x0220_090A, 1),          // block if 7 > 5
                          (0, 0x6000_0000), (0x0220_090C, 1),          // else
                          (0, 0x4000_0000), (0x0220_090E, 1)]),        // endif
            actionReplay([(0x9A20_0900, 5), (0x0220_0910, 1),          // block if 7 < 5
                          (0, 0x6000_0000), (0x0220_0912, 1),
                          (0, 0x4000_0000), (0x0220_0914, 1)]),
            actionReplay([(0x1A20_0920, 5), (0x0220_0922, 1)]),        // signed: -1 < 5
            actionReplay([(0x2A20_0920, 5), (0x0220_0924, 1)]),        // unsigned: 0xFFFF < 5 is false
        ], frames: 1)
        func at(_ offset: UInt32) -> UInt16 { gba.bus.load16(0x0200_0900 + offset) }
        XCTAssertEqual(at(0x02), 1, "equal")
        XCTAssertEqual([at(0x04), at(0x06), at(0x08)], [0, 0, 1], "a false condition skips two lines")
        XCTAssertEqual([at(0x0A), at(0x0C), at(0x0E)], [1, 0, 1], "true block skips the else part")
        XCTAssertEqual([at(0x10), at(0x12), at(0x14)], [0, 1, 1], "false block runs the else part")
        XCTAssertEqual([at(0x22), at(0x24)], [1, 0], "signed and unsigned less")
    }

    func testActionReplayROMPatchAndIgnoredLines() throws {
        let gba = try makeIdleGBA()
        let original = gba.bus.load16(0x0800_0100)
        let code = try CheatCode(actionReplay([
            (0xC400_0100, 0),                           // master code hook
            (0x1234_5678, 0x001D_C0DE),                 // game ID
            (0, 0x1800_0080), (0x0000_ABCD, 0),         // ROM patch at 0x08000000 + 0x80 * 2
            (0x0220_0A00, 0x0000_0001),
        ]))
        XCTAssertEqual(code.format, .actionReplay)
        gba.cheats = [code]
        XCTAssertEqual(gba.bus.load16(0x0800_0100), 0xABCD)
        gba.cheats = []
        XCTAssertEqual(gba.bus.load16(0x0800_0100), original)
    }

    func testActionReplayUnsupportedCodes() {
        let cases: [((UInt32, UInt32), String)] = [
            ((0x4220_0900, 1), "An Action Replay pointer code"),
            ((0xCA20_0900, 1), "An Action Replay condition that turns codes off"),
            ((0, 0x0800_0000), "An Action Replay slowdown code"),
            ((0, 0x1000_0000), "An Action Replay button code"),
            ((0xDEAD_FACE, 0x1234), "Changing the Action Replay encryption key (DEADFACE)"),
        ]
        for (line, what) in cases {
            XCTAssertThrowsError(try CheatCode(actionReplay([line, (0x0220_0A00, 1)])), what) {
                XCTAssertEqual($0 as? CheatError, .unsupported(line: 1, what: what))
            }
        }
    }

    func testEncryptedFormatDetection() throws {
        XCTAssertEqual(try CheatCode(gameShark([(0x1200_0602, 0xBEEF)])).format, .gameShark)
        XCTAssertEqual(try CheatCode(actionReplay([(0x0220_0602, 0xBEEF)])).format, .actionReplay)
        XCTAssertThrowsError(try CheatCode("12345678 9ABCDEF0")) {
            XCTAssertEqual($0 as? CheatError, .undecodable(line: 1), "nonsense with both keys")
        }
    }
}
