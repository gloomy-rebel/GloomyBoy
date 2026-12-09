import Foundation

/// The console a game is for.
public enum GamePlatform: String, Codable, Sendable, CaseIterable {
    case gba
    case gb
    case gbc

    /// The name shown to people.
    public var displayName: String {
        switch self {
        case .gba: return "Game Boy Advance"
        case .gb: return "Game Boy"
        case .gbc: return "Game Boy Color"
        }
    }

    /// The system short name OpenVGDB uses.
    var databaseName: String { rawValue.uppercased() }

    /// The libretro-thumbnails repository with this console's box art.
    var thumbnailRepository: String {
        switch self {
        case .gba: return "Nintendo_-_Game_Boy_Advance"
        case .gb: return "Nintendo_-_Game_Boy"
        case .gbc: return "Nintendo_-_Game_Boy_Color"
        }
    }

    /// The first bytes of the logo every Game Boy and Game Boy Color header carries at 0x104.
    private static let logo: [UInt8] = [0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B]

    /// Which console a ROM is for, or nil when it looks like none. Game Boy games are known by
    /// their header logo, Game Boy Advance games by the fixed byte at 0xB2; a file with no header
    /// is accepted by its extension.
    public static func detect(_ data: Data, fileName: String) -> GamePlatform? {
        let lower = fileName.lowercased()
        let base = data.startIndex
        if (0x150...(8 << 20)).contains(data.count), Array(data[base + 0x104 ..< base + 0x10C]) == logo {
            // Bit 7 of the flag at 0x143 marks a game with Color features.
            return data[base + 0x143] & 0x80 != 0 ? .gbc : .gb
        }
        if (0xC0...(32 << 20)).contains(data.count), data[base + 0xB2] == 0x96 || lower.hasSuffix(".gba") { return .gba }
        return nil
    }

    /// The platform a file name suggests.
    public static func fromExtension(_ fileName: String) -> GamePlatform? {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "gba", "agb": return .gba
        case "gb": return .gb
        case "gbc", "cgb": return .gbc
        default: return nil
        }
    }
}
