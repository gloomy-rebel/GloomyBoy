import Foundation
import XCTest
@testable import GloomyBoyCore

/// Assembles ARM/Thumb source with Xcode's clang (armv4t) and returns the .text bytes.
enum Assembler {
    static func assemble(_ source: String, file: StaticString = #filePath, line: UInt = #line) throws -> [UInt8] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("t.s"), obj = dir.appendingPathComponent("t.o")
        try (".syntax unified\n.text\n" + source + "\n.pool\n").write(to: src, atomically: true, encoding: .utf8)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["clang", "--target=armv4t-none-eabi", "-c", "-x", "assembler", src.path, "-o", obj.path]
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTFail("assembly failed:\n\(msg)", file: file, line: line)
            throw CocoaError(.fileReadCorruptFile)
        }
        return try textSection([UInt8](Data(contentsOf: obj)))
    }

    private static func textSection(_ d: [UInt8]) throws -> [UInt8] {
        func u32(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16 | Int(d[o + 3]) << 24 }
        func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
        let shoff = u32(0x20), shentsize = u16(0x2E), shnum = u16(0x30), shstrndx = u16(0x32)
        let strtab = u32(shoff + shstrndx * shentsize + 16)
        func name(_ i: Int) -> String {
            var o = strtab + u32(shoff + i * shentsize)
            var s = ""
            while d[o] != 0 { s.append(Character(UnicodeScalar(d[o]))); o += 1 }
            return s
        }
        for i in 0..<shnum where name(i) == ".rel.text" { XCTFail("unresolved relocations") }
        for i in 0..<shnum where name(i) == ".text" {
            let base = shoff + i * shentsize
            return Array(d[u32(base + 16)..<u32(base + 16) + u32(base + 20)])
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}

/// Builds a GBA running the given program from 0x08000000.
func makeGBA(_ source: String, rom extra: [UInt8] = [], file: StaticString = #filePath, line: UInt = #line) throws -> GBA {
    var code = try Assembler.assemble(source, file: file, line: line)
    code += extra
    return try GBA(cartridge: Cartridge(data: code))
}

/// Runs whole frames until the program reaches a `b .` loop (or the frame limit).
@discardableResult
func runUntilIdle(_ gba: GBA, frames: Int = 10) -> Int {
    for f in 0..<frames {
        gba.runFrame()
        let pc = gba.cpu.currentInstructionAddress
        let spinning = gba.cpu.thumb ? gba.bus.load16(pc) == 0xE7FE : gba.bus.load32(pc) == 0xEAFF_FFFE
        if spinning { return f }
    }
    return frames
}

extension GBA {
    var regs: [UInt32] { (0..<16).map { cpu.r[$0] } }
}
