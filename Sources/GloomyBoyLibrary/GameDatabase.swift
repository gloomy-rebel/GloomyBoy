import Foundation
import SQLite3

/// What the database knows about one ROM.
public struct GameInfo: Codable, Equatable, Sendable {
    /// The release title, e.g. "Pokémon: Emerald Version".
    public var title: String
    /// The No-Intro name, e.g. "Pokemon - Emerald Version (USA, Europe)". Covers are named after it.
    public var noIntroName: String

    public init(title: String, noIntroName: String) {
        self.title = title
        self.noIntroName = noIntroName
    }
}

public enum GameDatabaseError: Error, CustomStringConvertible, Equatable {
    case download(String)
    case tooLarge
    case unpack
    case unreadable(String)

    public var description: String {
        switch self {
        case .download(let reason): return "The game database could not be downloaded: \(reason)"
        case .tooLarge: return "The game database download is larger than expected."
        case .unpack: return "The game database could not be unpacked."
        case .unreadable(let reason): return "The game database could not be read: \(reason)"
        }
    }
}

/// Game titles and No-Intro names by ROM SHA-1, taken from OpenVGDB, a free game database
/// published on GitHub (the one OpenEmu uses). Only the Game Boy, Game Boy Color and Game Boy Advance entries are kept.
public struct GameDatabase: Sendable {
    public static let sourceURL = URL(string: "https://github.com/OpenVGDB/OpenVGDB/releases/download/v29.0/openvgdb.zip")!
    /// The download is a 9 MB zip; refuse anything far larger.
    static let maxDownloadSize = 64 << 20
    static let maxFieldLength = 512

    /// Entries keyed by upper-case hexadecimal SHA-1.
    public let entries: [String: GameInfo]

    public init(entries: [String: GameInfo]) { self.entries = entries }

    public func info(sha1: String) -> GameInfo? { entries[sha1.uppercased()] }

    // MARK: Index file

    /// Loads an index written by `save(to:)`.
    ///
    /// The index has a format version. Version 1 held only Game Boy Advance games, so it is
    /// refused and the app downloads the database again to pick up the Game Boy ones.
    static let indexVersion = 2

    private struct Index: Codable {
        var version: Int
        var entries: [String: GameInfo]
    }

    public static func load(from url: URL) throws -> GameDatabase {
        let index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: url))
        guard index.version == indexVersion else { throw GameDatabaseError.unreadable("the index is out of date") }
        return GameDatabase(entries: index.entries)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(Index(version: Self.indexVersion, entries: entries)).write(to: url, options: .atomic)
    }

    // MARK: Building the index

    /// Reads the Game Boy, Game Boy Color and Game Boy Advance entries from an OpenVGDB SQLite file. The file is a download, so it is
    /// opened read-only, values are read only as text, and odd rows are skipped.
    public static func readOpenVGDB(at url: URL) throws -> GameDatabase {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            let reason = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(db)
            throw GameDatabaseError.unreadable(reason)
        }
        defer { sqlite3_close(db) }

        // The first release of each ROM gives its title.
        let sql = """
            SELECT r.romHashSHA1, r.romExtensionlessFileName, rel.releaseTitleName
            FROM ROMs r
            JOIN SYSTEMS s ON s.systemID = r.systemID
            JOIN RELEASES rel ON rel.romID = r.romID
            WHERE s.systemShortName IN ('GBA', 'GB', 'GBC')
            ORDER BY rel.releaseID
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw GameDatabaseError.unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        func text(_ column: Int32) -> String? {
            guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
                  let bytes = sqlite3_column_text(statement, column) else { return nil }
            let value = String(cString: bytes).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty || value.count > maxFieldLength ? nil : value
        }

        var entries: [String: GameInfo] = [:]
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw GameDatabaseError.unreadable(String(cString: sqlite3_errmsg(db))) }
            guard let sha1 = text(0)?.uppercased(), sha1.count == 40, sha1.allSatisfy(\.isHexDigit),
                  let name = text(1), let title = text(2), entries[sha1] == nil else { continue }
            entries[sha1] = GameInfo(title: title, noIntroName: name)
        }
        guard !entries.isEmpty else { throw GameDatabaseError.unreadable("it has no Game Boy games") }
        return GameDatabase(entries: entries)
    }

    /// Downloads OpenVGDB, keeps its Game Boy entries and writes them to `indexURL`. The zip and the
    /// 42 MB database are deleted afterwards.
    public static func download(to indexURL: URL, session: URLSession = .shared) async throws -> GameDatabase {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("GloomyBoy-OpenVGDB-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let data = try await fetch(sourceURL, maxSize: maxDownloadSize, session: session)
        let zip = work.appendingPathComponent("openvgdb.zip")
        try data.write(to: zip)

        // Unpack with the system's ditto; the zip holds one file, openvgdb.sqlite.
        let unpacked = work.appendingPathComponent("unpacked")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
        try ditto.run()
        ditto.waitUntilExit()
        let sqlite = unpacked.appendingPathComponent("openvgdb.sqlite")
        guard ditto.terminationStatus == 0, FileManager.default.fileExists(atPath: sqlite.path) else {
            throw GameDatabaseError.unpack
        }

        let database = try readOpenVGDB(at: sqlite)
        try database.save(to: indexURL)
        return database
    }

    /// Downloads `url`, refusing responses other than HTTP 200 and bodies over `maxSize`.
    static func fetch(_ url: URL, maxSize: Int, session: URLSession) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw GameDatabaseError.download(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw GameDatabaseError.download("no HTTP response") }
        guard http.statusCode == 200 else { throw GameDatabaseError.download("HTTP \(http.statusCode)") }
        guard data.count <= maxSize else { throw GameDatabaseError.tooLarge }
        return data
    }

    // MARK: Covers

    /// The file name libretro-thumbnails uses for a game: its No-Intro name with the
    /// characters &*/:`<>?\| replaced by underscores.
    public static func thumbnailName(_ noIntroName: String) -> String {
        String(noIntroName.map { "&*/:`<>?\\|".contains($0) ? "_" : $0 })
    }
}
