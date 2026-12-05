import Foundation

/// Why a cheat could not be read.
public enum CheatError: Error, Equatable, CustomStringConvertible {
    case empty
    case badLine(line: Int, text: String)
    case mixedFormats(line: Int)
    case unsupported(line: Int, what: String)
    case incomplete(line: Int)

    public var description: String {
        switch self {
        case .empty:
            return "The cheat has no code lines."
        case .badLine(let line, let text):
            return "Line \(line): \"\(text)\" is not a code. Use XXXXXXXX YYYY (CodeBreaker) or XXXXXXXX YYYYYYYY (GameShark)."
        case .mixedFormats(let line):
            return "Line \(line): CodeBreaker and GameShark lines cannot be mixed in one cheat."
        case .unsupported(let line, let what):
            return "Line \(line): \(what) is not supported."
        case .incomplete(let line):
            return "Line \(line): the code needs more lines after it."
        }
    }
}

/// One cheat: CodeBreaker codes (`XXXXXXXX YYYY`) or GameShark v1/v2 codes
/// (`XXXXXXXX YYYYYYYY`, encrypted), compiled into memory operations the GBA applies once
/// per frame.
///
/// Lines may be separated by newlines, `;` or `,`; spaces and case are ignored and `#` starts
/// a comment. The format is recognised from the length of the lines.
public struct CheatCode: Equatable {
    public enum Format: Equatable { case codeBreaker, gameShark }

    public let text: String
    public let format: Format
    let ops: [CheatOp]
    /// 16-bit ROM patches (address, value), applied while the cheat is active.
    let romPatches: [ROMPatch]

    struct ROMPatch: Equatable { let address: UInt32; let value: UInt16 }

    public init(_ text: String) throws {
        self.text = text
        let lines = try CheatCode.lines(text)
        guard let first = lines.first else { throw CheatError.empty }
        format = first.words.count == 2 && first.hex.count == 16 ? .gameShark : .codeBreaker
        var reader = LineReader(lines: lines, format: format)
        var entries: [Entry] = []
        var patches: [ROMPatch] = []
        while let line = try reader.next() {
            switch format {
            case .codeBreaker: entries.append(try CheatCode.codeBreaker(line, &reader))
            case .gameShark: entries.append(try CheatCode.gameShark(line, &reader, &patches))
            }
        }
        ops = try CheatCode.flatten(entries, lines: lines)
        romPatches = patches
    }

    // MARK: Reading lines

    struct Line {
        let number: Int
        let hex: String
        let words: [UInt32]
    }

    private static func lines(_ text: String) throws -> [Line] {
        var result: [Line] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: { "\n\r;,".contains($0) }).enumerated() {
            let body = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let hex = body.filter { !$0.isWhitespace }.uppercased()
            guard !hex.isEmpty else { continue }
            let number = index + 1
            guard (hex.count == 12 || hex.count == 16), hex.allSatisfy(\.isHexDigit),
                  let high = UInt32(hex.prefix(8), radix: 16), let low = UInt32(hex.dropFirst(8), radix: 16) else {
                throw CheatError.badLine(line: number, text: String(raw).trimmingCharacters(in: .whitespaces))
            }
            result.append(Line(number: number, hex: hex, words: [high, low]))
        }
        return result
    }

    struct LineReader {
        let lines: [Line]
        let format: Format
        var index = 0

        mutating func next() throws -> Line? {
            guard index < lines.count else { return nil }
            let line = lines[index]
            index += 1
            let width = format == .gameShark ? 16 : 12
            guard line.hex.count == width else { throw CheatError.mixedFormats(line: line.number) }
            return format == .gameShark ? CheatCode.decrypt(line) : line
        }

        /// The next line of a multi-line code.
        mutating func continuation(after line: Line) throws -> Line {
            guard let next = try next() else { throw CheatError.incomplete(line: line.number) }
            return next
        }
    }

    // MARK: Compiling

    /// A code before conditions are resolved: either operations, or a condition that guards
    /// the next `codes` codes.
    enum Entry {
        case ops([CheatOp], line: Int)
        case condition(CheatCondition, codes: Int, line: Int)
    }

    private static func flatten(_ entries: [Entry], lines: [Line]) throws -> [CheatOp] {
        // Operations each entry expands to, with conditions guarding their following entries.
        var sizes = [Int](repeating: 0, count: entries.count)
        for i in entries.indices.reversed() {
            switch entries[i] {
            case .ops(let ops, _): sizes[i] = ops.count
            case .condition(_, let codes, let line):
                guard i + codes < entries.count else { throw CheatError.incomplete(line: line) }
                sizes[i] = 1 + sizes[(i + 1)...(i + codes)].reduce(0, +)
            }
        }
        var ops: [CheatOp] = []
        for (i, entry) in entries.enumerated() {
            switch entry {
            case .ops(let list, _): ops += list
            case .condition(let condition, let codes, _):
                let guarded = sizes[(i + 1)...(i + codes)].reduce(0, +)
                ops.append(.when(condition, skip: guarded))
            }
        }
        return ops
    }

    /// CodeBreaker: the first digit is the code type, then a 28-bit address and a 16-bit value.
    private static func codeBreaker(_ line: Line, _ reader: inout LineReader) throws -> Entry {
        let type = line.words[0] >> 28
        let address = line.words[0] & 0x0FFF_FFFF
        let value = UInt16(truncatingIfNeeded: line.words[1])
        let n = line.number
        switch type {
        case 0x0, 0x1: return .ops([], line: n) // master code: game ID and hook
        case 0x2: return .ops([.or16(address, value)], line: n)
        case 0x3: return .ops([.write8(address, UInt8(truncatingIfNeeded: value))], line: n)
        case 0x4:
            let next = try reader.continuation(after: line)
            let count = Int(next.words[0] & 0xFFFF)
            let valueStep = UInt16(next.words[0] >> 16)
            let addressStep = next.words[1] & 0xFFFF
            return .ops([.slide16(address, value, count: count, addressStep: addressStep, valueStep: valueStep)], line: n)
        case 0x5:
            // Super code: the bytes follow as written, six per line.
            var bytes: [UInt8] = []
            while bytes.count < Int(value) {
                let next = try reader.continuation(after: line)
                bytes += stride(from: 0, to: 12, by: 2).map { UInt8(next.hex.dropFirst($0).prefix(2), radix: 16)! }
            }
            return .ops([.bytes(address, Array(bytes.prefix(Int(value))))], line: n)
        case 0x6: return .ops([.and16(address, value)], line: n)
        case 0x7: return .condition(.equal(address, value), codes: 1, line: n)
        case 0x8: return .ops([.write16(address, value)], line: n)
        case 0x9: throw CheatError.unsupported(line: n, what: "An encrypted CodeBreaker code (type 9)")
        case 0xA: return .condition(.notEqual(address, value), codes: 1, line: n)
        case 0xB: return .condition(.greater(address, value), codes: 1, line: n)
        case 0xC: return .condition(.less(address, value), codes: 1, line: n)
        case 0xD:
            guard address == 0x20 else {
                throw CheatError.unsupported(line: n, what: String(format: "The special condition D%07X", address))
            }
            return .condition(.keysHeld(value & 0x3FF), codes: 1, line: n)
        case 0xE: return .ops([.add16(address, value)], line: n)
        default: return .condition(.anyBits(address, value), codes: 1, line: n)
        }
    }

    /// GameShark v1/v2, after decryption: the first digit of the first word is the code type.
    private static func gameShark(_ line: Line, _ reader: inout LineReader, _ patches: inout [ROMPatch]) throws -> Entry {
        let op1 = line.words[0], op2 = line.words[1]
        let address = op1 & 0x0FFF_FFFF
        let n = line.number
        if op1 == 0xDEAD_FACE {
            throw CheatError.unsupported(line: n, what: "Changing the GameShark encryption key (DEADFACE)")
        }
        if op2 == 0x001D_C0DE { return .ops([], line: n) } // game ID line of a master code
        switch op1 >> 28 {
        case 0x0: return .ops([.write8(address, UInt8(truncatingIfNeeded: op2))], line: n)
        case 0x1: return .ops([.write16(address, UInt16(truncatingIfNeeded: op2))], line: n)
        case 0x2: return .ops([.write32(address, op2)], line: n)
        case 0x3:
            // Group write: the value goes to the addresses listed on the following lines.
            let count = Int(op1 & 0xFFFF)
            var targets: [UInt32] = []
            while targets.count < count {
                let next = try reader.continuation(after: line)
                targets += next.words
            }
            return .ops(targets.prefix(count).map { .write32($0 & 0x0FFF_FFFF, op2) }, line: n)
        case 0x6:
            patches.append(ROMPatch(address: 0x0800_0000 | ((op1 << 1) & 0x01FF_FFFE), value: UInt16(truncatingIfNeeded: op2)))
            return .ops([], line: n)
        case 0xD: return .condition(.equal(address, UInt16(truncatingIfNeeded: op2)), codes: 1, line: n)
        case 0xE:
            let codes = Int((op1 >> 16) & 0xFF)
            return .condition(.equal(op2 & 0x0FFF_FFFF, UInt16(truncatingIfNeeded: op1)), codes: codes, line: n)
        case 0xF: return .ops([], line: n) // master code: hook address
        case 0x8:
            throw CheatError.unsupported(line: n, what: "A GameShark button or slowdown code (type 8)")
        default:
            throw CheatError.unsupported(line: n, what: String(format: "GameShark code type %X", op1 >> 28))
        }
    }

    // MARK: GameShark encryption

    /// The key GameShark v1/v2 codes are encrypted with (TEA, 32 rounds).
    static let gameSharkKey: [UInt32] = [0x09F4_FBBD, 0x9681_884A, 0x3520_27E9, 0xF3DE_E5A7]
    private static let teaDelta: UInt32 = 0x9E37_79B9

    static func decrypt(_ line: Line) -> Line {
        var op1 = line.words[0], op2 = line.words[1]
        let k = gameSharkKey
        var sum: UInt32 = 0xC6EF_3720
        for _ in 0..<32 {
            op2 &-= ((op1 << 4) &+ k[2]) ^ (op1 &+ sum) ^ ((op1 >> 5) &+ k[3])
            op1 &-= ((op2 << 4) &+ k[0]) ^ (op2 &+ sum) ^ ((op2 >> 5) &+ k[1])
            sum &-= teaDelta
        }
        return Line(number: line.number, hex: line.hex, words: [op1, op2])
    }

    /// Encrypts a decrypted GameShark line (the inverse of `decrypt`).
    static func encryptGameShark(_ op1: UInt32, _ op2: UInt32) -> (UInt32, UInt32) {
        var a = op1, b = op2
        let k = gameSharkKey
        var sum: UInt32 = 0
        for _ in 0..<32 {
            sum &+= teaDelta
            a &+= ((b << 4) &+ k[0]) ^ (b &+ sum) ^ ((b >> 5) &+ k[1])
            b &+= ((a << 4) &+ k[2]) ^ (a &+ sum) ^ ((a >> 5) &+ k[3])
        }
        return (a, b)
    }
}

enum CheatCondition: Equatable {
    case equal(UInt32, UInt16)
    case notEqual(UInt32, UInt16)
    case greater(UInt32, UInt16)
    case less(UInt32, UInt16)
    case anyBits(UInt32, UInt16)
    /// All of these buttons (KEYINPUT bit layout) are held.
    case keysHeld(UInt16)
}

enum CheatOp: Equatable {
    case write8(UInt32, UInt8)
    case write16(UInt32, UInt16)
    case write32(UInt32, UInt32)
    case or16(UInt32, UInt16)
    case and16(UInt32, UInt16)
    case add16(UInt32, UInt16)
    case slide16(UInt32, UInt16, count: Int, addressStep: UInt32, valueStep: UInt16)
    case bytes(UInt32, [UInt8])
    /// Unless the condition holds, skip the next `skip` operations.
    case when(CheatCondition, skip: Int)
}

extension CheatCode {
    /// Runs the cheat's memory operations. `pressed` holds the buttons down (1 = pressed).
    func apply(_ bus: Bus, pressed: UInt16) {
        func read16(_ a: UInt32) -> UInt16 { bus.load16(a & ~1) }
        func holds(_ c: CheatCondition) -> Bool {
            switch c {
            case .equal(let a, let v): return read16(a) == v
            case .notEqual(let a, let v): return read16(a) != v
            case .greater(let a, let v): return read16(a) > v
            case .less(let a, let v): return read16(a) < v
            case .anyBits(let a, let v): return read16(a) & v != 0
            case .keysHeld(let keys): return pressed & keys == keys
            }
        }
        var i = 0
        while i < ops.count {
            switch ops[i] {
            case .write8(let a, let v): bus.store8(a, v)
            case .write16(let a, let v): bus.store16(a & ~1, v)
            case .write32(let a, let v): bus.store32(a & ~3, v)
            case .or16(let a, let v): bus.store16(a & ~1, read16(a) | v)
            case .and16(let a, let v): bus.store16(a & ~1, read16(a) & v)
            case .add16(let a, let v): bus.store16(a & ~1, read16(a) &+ v)
            case .slide16(let a, let v, let count, let addressStep, let valueStep):
                var address = a, value = v
                for _ in 0..<count {
                    bus.store16(address & ~1, value)
                    address &+= addressStep
                    value &+= valueStep
                }
            case .bytes(let a, let bytes):
                for (offset, b) in bytes.enumerated() { bus.store8(a &+ UInt32(offset), b) }
            case .when(let condition, let skip):
                if !holds(condition) { i += skip }
            }
            i += 1
        }
    }
}
