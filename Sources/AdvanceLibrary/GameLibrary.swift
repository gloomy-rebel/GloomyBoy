import CryptoKit
import Foundation

/// A game in the library.
public struct LibraryGame: Codable, Equatable, Identifiable, Sendable {
    /// Upper-case hexadecimal SHA-1 of the ROM.
    public let id: String
    /// The title from the game database, or the file name when the game isn't listed.
    public var title: String
    /// The No-Intro name from the game database, used to find the cover.
    public var noIntroName: String?
    /// The ROM's file name, kept for the library copy so saves, states and cheats keep their names.
    public var fileName: String
    /// Where the ROM was added from. The file there is never changed or removed.
    public var originalPath: String
    /// The four-letter code from the ROM header, e.g. "BPEE".
    public var gameCode: String
    public var added: Date
}

public enum LibraryError: Error, CustomStringConvertible, Equatable {
    case notAROM(String)
    case unreadable(String)

    public var description: String {
        switch self {
        case .notAROM(let name): return "“\(name)” is not a Game Boy Advance ROM."
        case .unreadable(let reason): return "The file could not be read: \(reason)"
        }
    }
}

/// The game library: copies of the user's ROMs and a list of them, kept under one folder.
///
///     library.json            the list
///     ROMs/<sha1>/<file name> copies of the ROMs
///     Covers/<sha1>.png       cached box art (see CoverStore)
///
/// Use it from one thread (the app uses the main thread).
public final class GameLibrary {
    /// The largest GBA ROM is 32 MB; the header ends at 0xC0.
    static let maxROMSize = 32 << 20
    static let minROMSize = 0xC0

    public let root: URL
    public let covers: CoverStore
    public private(set) var games: [LibraryGame] = []

    private var listURL: URL { root.appendingPathComponent("library.json") }
    private var romsDirectory: URL { root.appendingPathComponent("ROMs") }

    public init(root: URL, session: URLSession = .shared) {
        self.root = root
        covers = CoverStore(directory: root.appendingPathComponent("Covers"), session: session)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: listURL),
           let saved = try? JSONDecoder.library.decode([LibraryGame].self, from: data) {
            games = saved
        }
    }

    /// The library's copy of the game's ROM.
    public func romURL(for game: LibraryGame) -> URL {
        romsDirectory.appendingPathComponent(game.id).appendingPathComponent(game.fileName)
    }

    public func game(id: String) -> LibraryGame? { games.first { $0.id == id } }

    /// The game whose library copy is at `url`, if any.
    public func game(atCopy url: URL) -> LibraryGame? {
        let path = url.standardizedFileURL.path
        return games.first { romURL(for: $0).standardizedFileURL.path == path }
    }

    /// Copies the ROM at `url` into the library and lists it. Adding a game that is already
    /// listed returns the existing entry (restoring its copy if that went missing).
    @discardableResult
    public func add(_ url: URL, database: GameDatabase? = nil) throws -> LibraryGame {
        let name = url.lastPathComponent
        let data: Data
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.maxROMSize else { throw LibraryError.notAROM(name) }
            data = try Data(contentsOf: url)
        } catch let error as LibraryError {
            throw error
        } catch {
            throw LibraryError.unreadable(error.localizedDescription)
        }
        guard Self.looksLikeROM(data, fileName: name) else { throw LibraryError.notAROM(name) }

        let id = Self.sha1(data)
        var game = game(id: id) ?? LibraryGame(
            id: id, title: url.deletingPathExtension().lastPathComponent, noIntroName: nil,
            fileName: name, originalPath: url.path, gameCode: Self.gameCode(data),
            added: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)))  // whole seconds, as stored
        if let info = database?.info(sha1: id) {
            game.title = info.title
            game.noIntroName = info.noIntroName
        }

        let copy = romURL(for: game)
        if !FileManager.default.fileExists(atPath: copy.path) {
            do {
                try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: copy, options: .atomic)
            } catch {
                throw LibraryError.unreadable(error.localizedDescription)
            }
        }
        if let index = games.firstIndex(where: { $0.id == id }) {
            games[index] = game
        } else {
            games.append(game)
        }
        save()
        return game
    }

    /// Removes the game and the library's copy of its ROM. The original file and the cached
    /// cover are kept.
    public func remove(id: String) {
        games.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: romsDirectory.appendingPathComponent(id))
        save()
    }

    /// Fills in titles and No-Intro names from the database for games added before it was
    /// available. Returns true if anything changed.
    @discardableResult
    public func applyDatabase(_ database: GameDatabase) -> Bool {
        var changed = false
        for index in games.indices {
            guard let info = database.info(sha1: games[index].id),
                  games[index].title != info.title || games[index].noIntroName != info.noIntroName else { continue }
            games[index].title = info.title
            games[index].noIntroName = info.noIntroName
            changed = true
        }
        if changed { save() }
        return changed
    }

    private func save() {
        guard let data = try? JSONEncoder.library.encode(games) else { return }
        try? data.write(to: listURL, options: .atomic)
    }

    // MARK: ROM checks

    /// A GBA ROM has a header with the fixed byte 0x96 at 0xB2. Homebrew without a proper
    /// header is accepted when its name ends in .gba.
    static func looksLikeROM(_ data: Data, fileName: String) -> Bool {
        guard (minROMSize...maxROMSize).contains(data.count) else { return false }
        return data[data.startIndex + 0xB2] == 0x96 || fileName.lowercased().hasSuffix(".gba")
    }

    static func gameCode(_ data: Data) -> String {
        let bytes = data[data.startIndex + 0xAC ..< data.startIndex + 0xB0]
        guard bytes.allSatisfy({ (0x30...0x5A).contains($0) }) else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func sha1(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02X", $0) }.joined()
    }
}

private extension JSONEncoder {
    static var library: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var library: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
