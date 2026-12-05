import Foundation

/// Why a cheat could not be read.
public enum CheatError: Error, Equatable, CustomStringConvertible {
    case empty
    case badLine(line: Int, text: String)
    case mixedFormats(line: Int)
    case unsupported(line: Int, what: String)
    case incomplete(line: Int)
    /// The line decrypts to nonsense with every key: a typo, or a code for another device.
    case undecodable(line: Int)

    public var description: String {
        switch self {
        case .empty:
            return "The cheat has no code lines."
        case .badLine(let line, let text):
            return "Line \(line): \"\(text)\" is not a code. Use XXXXXXXX YYYY (CodeBreaker) or XXXXXXXX YYYYYYYY (GameShark or Action Replay)."
        case .mixedFormats(let line):
            return "Line \(line): CodeBreaker lines and GameShark or Action Replay lines cannot be mixed in one cheat."
        case .unsupported(let line, let what):
            return "Line \(line): \(what) is not supported."
        case .incomplete(let line):
            return "Line \(line): the code needs more lines after it."
        case .undecodable(let line):
            return "Line \(line) does not decode as a GameShark v1/v2 or Action Replay MAX code. Check it for typos; it may be for another device or game."
        }
    }
}

/// One cheat, compiled into memory operations the GBA applies once per frame. Three formats:
/// - CodeBreaker (`XXXXXXXX YYYY`, plain);
/// - GameShark v1/v2 (`XXXXXXXX YYYYYYYY`, encrypted);
/// - Action Replay MAX, also sold as GameShark v3 (`XXXXXXXX YYYYYYYY`, encrypted with
///   another key).
///
/// Lines may be separated by newlines, `;` or `,`; spaces and case are ignored and `#` starts
/// a comment. CodeBreaker is recognised by its shorter lines. The two encrypted formats look
/// alike, so both are tried and the one that decodes to sensible codes wins.
public struct CheatCode: Equatable {
    public enum Format: Equatable {
        case codeBreaker, gameShark, actionReplay

        public var name: String {
            switch self {
            case .codeBreaker: return "CodeBreaker"
            case .gameShark: return "GameShark v1/v2"
            case .actionReplay: return "Action Replay MAX / GameShark v3"
            }
        }
    }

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
        if first.hex.count == 12 {
            format = .codeBreaker
            (ops, romPatches) = try CheatCode.compile(lines, .codeBreaker)
            return
        }
        // The two encrypted formats look alike. Decrypted with the wrong key, a line turns into
        // random numbers, which rarely make a valid code; the key whose lines score higher wins.
        let scores = [Format.gameShark, .actionReplay].map { format in
            lines.reduce(0) { total, line in
                let key = format == .gameShark ? CheatCode.gameSharkKey : CheatCode.actionReplayKey
                return total + CheatCode.score(CheatCode.decrypt(line, key: key), format)
            }
        }
        guard scores.contains(where: { $0 > 0 }) else { throw CheatError.undecodable(line: first.number) }
        format = scores[1] > scores[0] ? .actionReplay : .gameShark
        (ops, romPatches) = try CheatCode.compile(lines, format)
    }

    /// How much a decrypted line looks like a code of that format on its own: 0 if it is not a
    /// known type with a sensible address, 2 if it is and the bits a value leaves unused are
    /// clear (as in real codes), 1 otherwise. Master-code lines score 2.
    private static func score(_ line: Line, _ format: Format) -> Int {
        let op1 = line.words[0], op2 = line.words[1]
        if op1 == 0xDEAD_FACE || op2 == 0x001D_C0DE { return 2 }
        func rate(_ valid: Bool, clean: Bool = true) -> Int { valid ? (clean ? 2 : 1) : 0 }
        if format == .gameShark {
            let address = op1 & 0x0FFF_FFFF
            switch op1 >> 28 {
            case 0x0: return rate(plausible(address, width: 1), clean: op2 >> 8 == 0)
            case 0x1, 0x8, 0xD: return rate(plausible(address, width: 2), clean: op2 >> 16 == 0)
            case 0x2: return rate(plausible(address, width: 4))
            case 0x3: return rate(op1 & 0x0FFF_0000 == 0 && (1...0xFF).contains(op1 & 0xFFFF))
            case 0x6: return rate(op1 & 0x0F00_0000 == 0, clean: op2 >> 16 == 0)
            case 0xE: return rate(op1 & 0x0F00_0000 == 0 && plausible(op2 & 0x0FFF_FFFF, width: 2))
            case 0xF: return rate(address & 0x0F00_0000 == 0x0800_0000, clean: op2 >> 16 == 0)
            default: return 0
            }
        }
        if op1 == 0 {
            return rate([0x00, 0x08, 0x10, 0x12, 0x14, 0x18, 0x1A, 0x1C, 0x1E, 0x40, 0x60, 0x80, 0x82, 0x84].contains(op2 >> 24))
        }
        switch op1 >> 24 {
        case 0xC4: return 1
        case 0xC6: return rate(op1 & 0x00FF_FFFF < 0x400, clean: op2 >> 8 == 0)
        case 0xC7: return rate(op1 & 0x00FF_FFFF < 0x400 && op1 & 1 == 0, clean: op2 >> 16 == 0)
        default: break
        }
        let widthCode = (op1 >> 25) & 3
        guard widthCode != 3 else { return 0 }
        if (op1 >> 27) & 7 == 0 && (op1 & 0x0100_0000 != 0 || op1 >> 30 == 3) { return 0 }
        let width = 1 << Int(widthCode)
        let address = (op1 & 0x000F_FFFF) | ((op1 & 0x00F0_0000) << 4)
        return rate(plausible(address, width: width), clean: width == 4 || op2 >> UInt32(width * 8) == 0)
    }

    private static func compile(_ lines: [Line], _ format: Format) throws -> ([CheatOp], [ROMPatch]) {
        var reader = LineReader(lines: lines, format: format)
        var entries: [Entry] = []
        var patches: [ROMPatch] = []
        while let line = try reader.next() {
            switch format {
            case .codeBreaker: entries.append(try codeBreaker(line, &reader))
            case .gameShark: entries.append(try gameShark(line, &reader, &patches))
            case .actionReplay: entries.append(try actionReplay(line, &reader, &patches))
            }
        }
        if format != .codeBreaker { try checkPlausible(entries) }
        return (try flatten(entries), patches)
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
            let width = format == .codeBreaker ? 12 : 16
            guard line.hex.count == width else { throw CheatError.mixedFormats(line: line.number) }
            switch format {
            case .codeBreaker: return line
            case .gameShark: return CheatCode.decrypt(line, key: CheatCode.gameSharkKey)
            case .actionReplay: return CheatCode.decrypt(line, key: CheatCode.actionReplayKey)
            }
        }

        /// The next line of a multi-line code.
        mutating func continuation(after line: Line) throws -> Line {
            guard let next = try next() else { throw CheatError.incomplete(line: line.number) }
            return next
        }
    }

    // MARK: Compiling

    /// A code before conditions are resolved.
    enum Entry {
        case ops([CheatOp], line: Int)
        /// A condition guarding the next `codes` codes.
        case condition(CheatCondition, codes: Int, line: Int)
        /// A condition guarding the codes up to the next ELSE or ENDIF (Action Replay).
        case block(CheatCondition, line: Int)
        case otherwise(line: Int)
        case endBlock(line: Int)

        var isBlockMarker: Bool {
            switch self {
            case .block, .otherwise, .endBlock: return true
            case .ops, .condition: return false
            }
        }
    }

    private static func flatten(_ entries: [Entry]) throws -> [CheatOp] {
        // Operations each entry expands to, with conditions counting the entries they guard.
        var sizes = [Int](repeating: 0, count: entries.count)
        for i in entries.indices.reversed() {
            switch entries[i] {
            case .ops(let ops, _): sizes[i] = ops.count
            case .condition(_, let codes, let line):
                guard i + codes < entries.count else { throw CheatError.incomplete(line: line) }
                if entries[(i + 1)...(i + codes)].contains(where: \.isBlockMarker) {
                    throw CheatError.unsupported(line: line, what: "A one-line condition in front of a condition block")
                }
                sizes[i] = 1 + sizes[(i + 1)...(i + codes)].reduce(0, +)
            case .block, .otherwise: sizes[i] = 1
            case .endBlock: sizes[i] = 0
            }
        }

        var ops: [CheatOp] = []
        // The open block: where its condition is, and the jump over its ELSE part if it has one.
        var open: (condition: CheatCondition, at: Int, jump: Int?)?
        func closeBlock() {
            guard let block = open else { return }
            if let jump = block.jump {
                ops[jump] = .jump(skip: ops.count - jump - 1)
            } else {
                ops[block.at] = .when(block.condition, skip: ops.count - block.at - 1)
            }
            open = nil
        }
        for (i, entry) in entries.enumerated() {
            switch entry {
            case .ops(let list, _):
                ops += list
            case .condition(let condition, let codes, _):
                ops.append(.when(condition, skip: sizes[(i + 1)...(i + codes)].reduce(0, +)))
            case .block(let condition, _):
                closeBlock() // a new block ends the previous one
                open = (condition, ops.count, nil)
                ops.append(.when(condition, skip: 0))
            case .otherwise(let line):
                guard let block = open, block.jump == nil else {
                    throw CheatError.unsupported(line: line, what: "An ELSE line outside a condition block")
                }
                ops.append(.jump(skip: 0))
                ops[block.at] = .when(block.condition, skip: ops.count - block.at - 1)
                open = (block.condition, block.at, ops.count - 1)
            case .endBlock(let line):
                guard open != nil else {
                    throw CheatError.unsupported(line: line, what: "An ENDIF line outside a condition block")
                }
                closeBlock()
            }
        }
        closeBlock()
        return ops
    }

    /// CodeBreaker: the first digit is the code type, then a 28-bit address and a 16-bit value.
    private static func codeBreaker(_ line: Line, _ reader: inout LineReader) throws -> Entry {
        let type = line.words[0] >> 28
        let address = line.words[0] & 0x0FFF_FFFF
        let value = UInt16(truncatingIfNeeded: line.words[1])
        let n = line.number
        func test(_ t: CheatCondition.Test) -> Entry {
            .condition(.compare(t, address: address, value: UInt32(value), width: 2), codes: 1, line: n)
        }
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
        case 0x7: return test(.equal)
        case 0x8: return .ops([.write16(address, value)], line: n)
        case 0x9: throw CheatError.unsupported(line: n, what: "An encrypted CodeBreaker code (type 9)")
        case 0xA: return test(.notEqual)
        case 0xB: return test(.greaterUnsigned)
        case 0xC: return test(.lessUnsigned)
        case 0xD:
            guard address == 0x20 else {
                throw CheatError.unsupported(line: n, what: String(format: "The special condition D%07X", address))
            }
            return .condition(.keysHeld(value & 0x3FF), codes: 1, line: n)
        case 0xE: return .ops([.add(address, UInt32(value), width: 2)], line: n)
        default: return test(.anyBits)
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
        case 0xD:
            return .condition(.compare(.equal, address: address, value: op2 & 0xFFFF, width: 2), codes: 1, line: n)
        case 0xE:
            let codes = Int((op1 >> 16) & 0xFF)
            return .condition(.compare(.equal, address: op2 & 0x0FFF_FFFF, value: op1 & 0xFFFF, width: 2), codes: codes, line: n)
        case 0xF: return .ops([], line: n) // master code: hook address
        case 0x8:
            throw CheatError.unsupported(line: n, what: "A GameShark button or slowdown code (type 8)")
        default:
            throw CheatError.undecodable(line: n)
        }
    }

    /// Action Replay MAX (GameShark v3), after decryption. The first word holds the code class
    /// (bits 31-30), a condition (29-27), the data width (26-25) and a packed address.
    private static func actionReplay(_ line: Line, _ reader: inout LineReader, _ patches: inout [ROMPatch]) throws -> Entry {
        let op1 = line.words[0], op2 = line.words[1]
        let n = line.number
        // Addresses keep their region in bits 23-20: 0x0225EE0 is 0x02025EE0.
        func address(_ x: UInt32) -> UInt32 { (x & 0x000F_FFFF) | ((x & 0x00F0_0000) << 4) }

        if op2 == 0x001D_C0DE { return .ops([], line: n) } // game ID line of a master code
        if op1 == 0 {
            // Special lines: the type is in the top byte of the second word.
            switch op2 >> 24 {
            case 0x00: return .ops([], line: n) // end of the list
            case 0x08: throw CheatError.unsupported(line: n, what: "An Action Replay slowdown code")
            case 0x10, 0x12, 0x14: throw CheatError.unsupported(line: n, what: "An Action Replay button code")
            case 0x18, 0x1A, 0x1C, 0x1E:
                // ROM patch: the value is the first word of the next line.
                let next = try reader.continuation(after: line)
                patches.append(ROMPatch(address: 0x0800_0000 &+ ((op2 & 0x00FF_FFFF) << 1),
                                        value: UInt16(truncatingIfNeeded: next.words[0])))
                return .ops([], line: n)
            case 0x40: return .endBlock(line: n)
            case 0x60: return .otherwise(line: n)
            case 0x80, 0x82, 0x84:
                // Fill: the next line holds the value, then the value step, count and address step.
                let width = 1 << Int((op2 >> 25) & 3)
                let next = try reader.continuation(after: line)
                let p = next.words[1]
                return .ops([fill(address(op2), next.words[0] & mask(width), width: width, count: Int((p >> 16) & 0xFF),
                                  addressStep: (p & 0xFFFF) * UInt32(width), valueStep: p >> 24)], line: n)
            default: return .ops([], line: n) // other special lines do nothing
            }
        }
        if op1 == 0xDEAD_FACE {
            throw CheatError.unsupported(line: n, what: "Changing the Action Replay encryption key (DEADFACE)")
        }
        switch op1 >> 24 {
        case 0xC4: return .ops([], line: n) // master code hook: cheats here run every frame anyway
        case 0xC6: return .ops([.write8(0x0400_0000 | (op1 & 0x00FF_FFFF), UInt8(truncatingIfNeeded: op2))], line: n)
        case 0xC7: return .ops([.write16(0x0400_0000 | (op1 & 0x00FF_FFFF), UInt16(truncatingIfNeeded: op2))], line: n)
        default: break
        }

        let kind = op1 >> 30
        let condition = Int((op1 >> 27) & 7)
        let widthCode = (op1 >> 25) & 3
        guard widthCode != 3 else { throw CheatError.undecodable(line: n) }
        let width = 1 << Int(widthCode)
        let target = address(op1)
        let value = op2 & mask(width)

        if condition != 0 {
            let tests: [CheatCondition.Test] = [.equal, .notEqual, .less, .greater, .lessUnsigned, .greaterUnsigned, .anyBits]
            let test = CheatCondition.compare(tests[condition - 1], address: target, value: value, width: width)
            switch kind {
            case 0: return .condition(test, codes: 1, line: n)
            case 1: return .condition(test, codes: 2, line: n)
            case 2: return .block(test, line: n)
            default: throw CheatError.unsupported(line: n, what: "An Action Replay condition that turns codes off")
            }
        }
        guard op1 & 0x0100_0000 == 0 else { throw CheatError.undecodable(line: n) }
        switch kind {
        case 0:
            // Write, repeated over the following addresses by the count above the value.
            let count = width == 1 ? Int(op2 >> 8) + 1 : width == 2 ? Int(op2 >> 16) + 1 : 1
            return .ops([fill(target, value, width: width, count: count, addressStep: UInt32(width), valueStep: 0)], line: n)
        case 1: throw CheatError.unsupported(line: n, what: "An Action Replay pointer code")
        case 2: return .ops([.add(target, value, width: width)], line: n)
        default: throw CheatError.undecodable(line: n)
        }
    }

    private static func mask(_ width: Int) -> UInt32 { width == 4 ? 0xFFFF_FFFF : (1 << UInt32(width * 8)) - 1 }

    /// A run of writes, or a single write when there is one.
    private static func fill(_ address: UInt32, _ value: UInt32, width: Int, count: Int, addressStep: UInt32, valueStep: UInt32) -> CheatOp {
        guard count == 1 else {
            return .fill(address, value, width: width, count: count, addressStep: addressStep, valueStep: valueStep)
        }
        switch width {
        case 1: return .write8(address, UInt8(truncatingIfNeeded: value))
        case 2: return .write16(address, UInt16(truncatingIfNeeded: value))
        default: return .write32(address, value)
        }
    }

    // MARK: Checking decrypted codes

    /// Memory a cheat may sensibly touch: work RAM, I/O, palette, VRAM and OAM.
    private static let regions: [Range<UInt32>] = [
        0x0200_0000..<0x0204_0000, 0x0300_0000..<0x0300_8000, 0x0400_0000..<0x0400_0400,
        0x0500_0000..<0x0500_0400, 0x0600_0000..<0x0601_8000, 0x0700_0000..<0x0700_0400,
    ]

    private static func plausible(_ address: UInt32, width: Int) -> Bool {
        address % UInt32(width) == 0 && regions.contains { $0.contains(address) && $0.contains(address + UInt32(width) - 1) }
    }

    /// Decrypting with the wrong key gives random addresses. Every address must be sensible,
    /// which tells the two encrypted formats apart and catches mistyped codes.
    private static func checkPlausible(_ entries: [Entry]) throws {
        for entry in entries {
            switch entry {
            case .ops(let ops, let line):
                for op in ops where !op.targets.allSatisfy({ plausible($0.address, width: $0.width) }) {
                    throw CheatError.undecodable(line: line)
                }
            case .condition(let condition, _, let line), .block(let condition, let line):
                if let t = condition.target, !plausible(t.address, width: t.width) {
                    throw CheatError.undecodable(line: line)
                }
            case .otherwise, .endBlock:
                break
            }
        }
    }

    // MARK: Encryption

    /// The key GameShark v1/v2 codes are encrypted with (TEA, 32 rounds).
    static let gameSharkKey: [UInt32] = [0x09F4_FBBD, 0x9681_884A, 0x3520_27E9, 0xF3DE_E5A7]
    /// The key Action Replay MAX (GameShark v3) codes are encrypted with.
    static let actionReplayKey: [UInt32] = [0x7AA9_648F, 0x7FAE_6994, 0xC0EF_AAD5, 0x4271_2C57]
    private static let teaDelta: UInt32 = 0x9E37_79B9

    static func decrypt(_ line: Line, key k: [UInt32]) -> Line {
        var op1 = line.words[0], op2 = line.words[1]
        var sum: UInt32 = 0xC6EF_3720
        for _ in 0..<32 {
            op2 &-= ((op1 << 4) &+ k[2]) ^ (op1 &+ sum) ^ ((op1 >> 5) &+ k[3])
            op1 &-= ((op2 << 4) &+ k[0]) ^ (op2 &+ sum) ^ ((op2 >> 5) &+ k[1])
            sum &-= teaDelta
        }
        return Line(number: line.number, hex: line.hex, words: [op1, op2])
    }

    /// Encrypts a decrypted line (the inverse of `decrypt`).
    static func encrypt(_ op1: UInt32, _ op2: UInt32, key k: [UInt32]) -> (UInt32, UInt32) {
        var a = op1, b = op2
        var sum: UInt32 = 0
        for _ in 0..<32 {
            sum &+= teaDelta
            a &+= ((b << 4) &+ k[0]) ^ (b &+ sum) ^ ((b >> 5) &+ k[1])
            b &+= ((a << 4) &+ k[2]) ^ (a &+ sum) ^ ((a >> 5) &+ k[3])
        }
        return (a, b)
    }

    static func encryptGameShark(_ op1: UInt32, _ op2: UInt32) -> (UInt32, UInt32) { encrypt(op1, op2, key: gameSharkKey) }
    static func encryptActionReplay(_ op1: UInt32, _ op2: UInt32) -> (UInt32, UInt32) { encrypt(op1, op2, key: actionReplayKey) }
}

enum CheatCondition: Equatable {
    enum Test: Equatable { case equal, notEqual, less, greater, lessUnsigned, greaterUnsigned, anyBits }

    /// Compares the `width`-byte value at `address` with `value`; `less` and `greater` are signed.
    case compare(Test, address: UInt32, value: UInt32, width: Int)
    /// All of these buttons (KEYINPUT bit layout) are held.
    case keysHeld(UInt16)

    var target: (address: UInt32, width: Int)? {
        if case .compare(_, let address, _, let width) = self { return (address, width) }
        return nil
    }
}

enum CheatOp: Equatable {
    case write8(UInt32, UInt8)
    case write16(UInt32, UInt16)
    case write32(UInt32, UInt32)
    case or16(UInt32, UInt16)
    case and16(UInt32, UInt16)
    case add(UInt32, UInt32, width: Int)
    case slide16(UInt32, UInt16, count: Int, addressStep: UInt32, valueStep: UInt16)
    case bytes(UInt32, [UInt8])
    /// `count` writes of `width` bytes, stepping the address and the value after each.
    case fill(UInt32, UInt32, width: Int, count: Int, addressStep: UInt32, valueStep: UInt32)
    /// Unless the condition holds, skip the next `skip` operations.
    case when(CheatCondition, skip: Int)
    /// Skip the next `skip` operations.
    case jump(skip: Int)

    /// The memory the operation writes: first and last address, with the access width.
    var targets: [(address: UInt32, width: Int)] {
        switch self {
        case .write8(let a, _): return [(a, 1)]
        case .write16(let a, _), .or16(let a, _), .and16(let a, _): return [(a, 2)]
        case .write32(let a, _): return [(a, 4)]
        case .add(let a, _, let width): return [(a, width)]
        case .slide16(let a, _, let count, let step, _): return count > 0 ? [(a, 2), (a &+ step &* UInt32(count - 1), 2)] : []
        case .bytes(let a, let bytes): return bytes.isEmpty ? [] : [(a, 1), (a &+ UInt32(bytes.count - 1), 1)]
        case .fill(let a, _, let width, let count, let step, _):
            return count > 0 ? [(a, width), (a &+ step &* UInt32(count - 1), width)] : []
        case .when, .jump: return []
        }
    }
}

extension CheatCode {
    /// Runs the cheat's memory operations. `pressed` holds the buttons down (1 = pressed).
    func apply(_ bus: Bus, pressed: UInt16) {
        func read(_ a: UInt32, _ width: Int) -> UInt32 {
            switch width {
            case 1: return UInt32(bus.load8(a))
            case 2: return UInt32(bus.load16(a & ~1))
            default: return bus.load32(a & ~3)
            }
        }
        func write(_ a: UInt32, _ v: UInt32, _ width: Int) {
            switch width {
            case 1: bus.store8(a, UInt8(truncatingIfNeeded: v))
            case 2: bus.store16(a & ~1, UInt16(truncatingIfNeeded: v))
            default: bus.store32(a & ~3, v)
            }
        }
        func signed(_ v: UInt32, _ width: Int) -> Int32 {
            let shift = UInt32(32 - width * 8)
            return Int32(bitPattern: v << shift) >> shift
        }
        func holds(_ c: CheatCondition) -> Bool {
            switch c {
            case .compare(let test, let a, let v, let width):
                let x = read(a, width)
                switch test {
                case .equal: return x == v
                case .notEqual: return x != v
                case .less: return signed(x, width) < signed(v, width)
                case .greater: return signed(x, width) > signed(v, width)
                case .lessUnsigned: return x < v
                case .greaterUnsigned: return x > v
                case .anyBits: return x & v != 0
                }
            case .keysHeld(let keys): return pressed & keys == keys
            }
        }
        var i = 0
        while i < ops.count {
            switch ops[i] {
            case .write8(let a, let v): bus.store8(a, v)
            case .write16(let a, let v): bus.store16(a & ~1, v)
            case .write32(let a, let v): bus.store32(a & ~3, v)
            case .or16(let a, let v): write(a, read(a, 2) | UInt32(v), 2)
            case .and16(let a, let v): write(a, read(a, 2) & UInt32(v), 2)
            case .add(let a, let v, let width): write(a, read(a, width) &+ v, width)
            case .slide16(let a, let v, let count, let addressStep, let valueStep):
                var address = a, value = v
                for _ in 0..<count {
                    bus.store16(address & ~1, value)
                    address &+= addressStep
                    value &+= valueStep
                }
            case .bytes(let a, let bytes):
                for (offset, b) in bytes.enumerated() { bus.store8(a &+ UInt32(offset), b) }
            case .fill(let a, let v, let width, let count, let addressStep, let valueStep):
                var address = a, value = v
                for _ in 0..<count {
                    write(address, value, width)
                    address &+= addressStep
                    value &+= valueStep
                }
            case .when(let condition, let skip):
                if !holds(condition) { i += skip }
            case .jump(let skip):
                i += skip
            }
            i += 1
        }
    }
}
