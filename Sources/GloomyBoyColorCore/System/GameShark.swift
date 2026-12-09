/// A GameShark code for the Game Boy and Game Boy Color: eight hex digits `TTVVLLHH`.
/// It writes the value `VV` to the address `HHLL` every frame. `TT` is 01 for the current
/// memory banks, 80 or 81 to pick a video RAM bank, and 90 to 97 to pick a work RAM bank.
public struct GameSharkCode: Equatable, Sendable {
    public enum Bank: Equatable, Sendable {
        case current
        case video(Int)
        case work(Int)
    }

    public enum ParseError: Error, CustomStringConvertible, Equatable {
        case badFormat
        case unsupportedType(UInt8)

        public var description: String {
            switch self {
            case .badFormat: return "A GameShark code is eight hex digits, like 01FF16D0."
            case .unsupportedType(let t):
                return "GameShark code type \(String(t, radix: 16, uppercase: true)) is not supported."
            }
        }
    }

    public let bank: Bank
    public let value: UInt8
    public let address: UInt16

    public init(_ text: String) throws {
        let digits = text.filter { !$0.isWhitespace && $0 != "-" }
        guard digits.count == 8, digits.allSatisfy(\.isHexDigit) else { throw ParseError.badFormat }
        let bytes = stride(from: 0, to: 8, by: 2).map { i -> UInt8 in
            let start = digits.index(digits.startIndex, offsetBy: i)
            return UInt8(digits[start..<digits.index(start, offsetBy: 2)], radix: 16)!
        }
        switch bytes[0] {
        case 0x01: bank = .current
        case 0x80, 0x81: bank = .video(Int(bytes[0] & 1))
        case 0x90...0x97: bank = .work(Int(bytes[0] & 7))
        default: throw ParseError.unsupportedType(bytes[0])
        }
        value = bytes[1]
        address = UInt16(bytes[3]) << 8 | UInt16(bytes[2])
    }
}

extension GBBus {
    /// Applies one cheat. Cartridge ROM addresses are ignored, since writes there would change
    /// the mapper instead of memory.
    func poke(_ code: GameSharkCode) {
        let address = code.address
        guard address >= 0x8000 else { return }
        switch code.bank {
        case .video(let bank) where address < 0xA000 && isColor:
            vram[bank << 13 | Int(address & 0x1FFF)] = code.value
        case .work(let bank) where address >= 0xD000 && address < 0xE000 && isColor:
            wram[(bank == 0 ? 1 : bank) << 12 | Int(address & 0xFFF)] = code.value
        default:
            write(address, code.value)
        }
    }
}
