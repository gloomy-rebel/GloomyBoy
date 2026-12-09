import Foundation
import SQLite3
import XCTest
@testable import GloomyBoyLibrary

final class LibraryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A ROM-shaped file: a header with the fixed byte and a game code, then `fill`.
    private func makeROM(_ name: String, code: String = "BPEE", fill: UInt8 = 0) throws -> URL {
        var data = Data(repeating: fill, count: 0x400)
        data.replaceSubrange(0xAC..<0xB0, with: Array(code.utf8))
        data[0xB2] = 0x96
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: Database

    /// Writes a small SQLite file with OpenVGDB's tables and a few rows.
    private func makeOpenVGDB() throws -> URL {
        let url = folder.appendingPathComponent("openvgdb.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE SYSTEMS (systemID INTEGER PRIMARY KEY, systemName TEXT, systemShortName TEXT);
            CREATE TABLE ROMs (romID INTEGER PRIMARY KEY, systemID INTEGER, romHashSHA1 TEXT, romExtensionlessFileName TEXT);
            CREATE TABLE RELEASES (releaseID INTEGER PRIMARY KEY, romID INTEGER, releaseTitleName TEXT);
            INSERT INTO SYSTEMS VALUES (19, 'Nintendo Game Boy', 'GB'), (20, 'Nintendo Game Boy Advance', 'GBA');
            INSERT INTO ROMs VALUES
                (1, 20, 'F3AE088181BF583E55DAF962A92BB46F4F1D07B7', 'Pokemon - Emerald Version (USA, Europe)'),
                (2, 19, '1111111111111111111111111111111111111111', 'Some Game Boy Game (USA)'),
                (3, 20, 'not a hash', 'Broken Row'),
                (4, 20, '2222222222222222222222222222222222222222', NULL);
            INSERT INTO RELEASES VALUES
                (10, 1, 'Pokémon: Emerald Version'), (11, 1, 'Pokémon: Emerald (second release)'),
                (12, 2, 'Some Game Boy Game'), (13, 3, 'Broken'), (14, 4, 'No Name');
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        return url
    }

    func testReadsGameEntriesFromOpenVGDB() throws {
        let database = try GameDatabase.readOpenVGDB(at: makeOpenVGDB())
        XCTAssertEqual(database.entries.count, 2, "well-formed Game Boy and Game Boy Advance rows are kept")
        XCTAssertEqual(database.info(sha1: "1111111111111111111111111111111111111111")?.title, "Some Game Boy Game")
        let info = try XCTUnwrap(database.info(sha1: "f3ae088181bf583e55daf962a92bb46f4f1d07b7"))
        XCTAssertEqual(info, GameInfo(title: "Pokémon: Emerald Version", noIntroName: "Pokemon - Emerald Version (USA, Europe)"))

        let index = folder.appendingPathComponent("games.json")
        try database.save(to: index)
        XCTAssertEqual(try GameDatabase.load(from: index).entries, database.entries)
    }

    func testRejectsADatabaseWithoutGames() throws {
        let url = folder.appendingPathComponent("junk.sqlite")
        try Data("not a database".utf8).write(to: url)
        XCTAssertThrowsError(try GameDatabase.readOpenVGDB(at: url))
    }

    func testThumbnailNames() {
        XCTAssertEqual(GameDatabase.thumbnailName("Pokemon - Emerald Version (USA, Europe)"), "Pokemon - Emerald Version (USA, Europe)")
        XCTAssertEqual(GameDatabase.thumbnailName("A&B: C/D *E* `F` <G> H? I\\J|K"), "A_B_ C_D _E_ _F_ _G_ H_ I_J_K")
        XCTAssertEqual(CoverStore.remoteURL(for: "Mario & Luigi (USA)").absoluteString,
                       "https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Game_Boy_Advance/master/Named_Boxarts/Mario%20_%20Luigi%20(USA).png")
    }

    // MARK: Library

    func testAddCopiesTheROMAndKeepsItsName() throws {
        let original = try makeROM("emerald.gba")
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        let database = GameDatabase(entries: [GameLibrary.sha1(try Data(contentsOf: original)):
            GameInfo(title: "Pokémon: Emerald Version", noIntroName: "Pokemon - Emerald Version (USA, Europe)")])
        let game = try library.add(original, database: database)

        XCTAssertEqual(game.title, "Pokémon: Emerald Version")
        XCTAssertEqual(game.gameCode, "BPEE")
        XCTAssertEqual(game.originalPath, original.path)
        let copy = library.romURL(for: game)
        XCTAssertEqual(copy.lastPathComponent, "emerald.gba", "saves are named after the file")
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))

        // The copy outlives the original, and the list is saved.
        try FileManager.default.removeItem(at: original)
        let reopened = GameLibrary(root: library.root)
        XCTAssertEqual(reopened.games, [game])
        XCTAssertTrue(FileManager.default.fileExists(atPath: reopened.romURL(for: game).path))
        XCTAssertEqual(reopened.game(atCopy: copy), game)
    }

    func testTheSameGameIsListedOnce() throws {
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        let first = try library.add(try makeROM("a.gba"))
        let again = try library.add(try makeROM("renamed.gba"))
        XCTAssertEqual(library.games.count, 1)
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(again.fileName, "a.gba")
        XCTAssertEqual(first.title, "a", "without the database, the file name is the title")
    }

    func testRemoveKeepsTheOriginalAndTheCover() throws {
        let original = try makeROM("game.gba")
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        let game = try library.add(original)
        let cover = library.covers.url(for: game.id)
        try Data("png".utf8).write(to: cover)

        library.remove(id: game.id)
        XCTAssertTrue(library.games.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.romURL(for: game).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path), "the user's file stays")
        XCTAssertEqual(library.covers.cachedCover(for: game.id), cover, "the cover stays cached")

        // Adding it again finds the cover without a download.
        let again = try library.add(original)
        XCTAssertNotNil(library.covers.cachedCover(for: again.id))
    }

    func testRejectsFilesThatAreNotROMs() throws {
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        let text = folder.appendingPathComponent("notes.txt")
        try Data(repeating: 0x41, count: 0x400).write(to: text)
        XCTAssertThrowsError(try library.add(text)) { XCTAssertEqual($0 as? LibraryError, .notAROM("notes.txt")) }
        let tiny = folder.appendingPathComponent("tiny.gba")
        try Data(repeating: 0, count: 16).write(to: tiny)
        XCTAssertThrowsError(try library.add(tiny))
        XCTAssertTrue(library.games.isEmpty)

        // Homebrew without a header is accepted when it is named .gba.
        let homebrew = folder.appendingPathComponent("demo.gba")
        try Data(repeating: 0xEA, count: 0x400).write(to: homebrew)
        XCTAssertNoThrow(try library.add(homebrew))
    }

    func testDatabaseFillsInTitlesLater() throws {
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        let game = try library.add(try makeROM("emerald.gba"))
        XCTAssertNil(game.noIntroName)
        let database = GameDatabase(entries: [game.id: GameInfo(title: "Pokémon: Emerald Version", noIntroName: "Pokemon - Emerald Version (USA, Europe)")])
        XCTAssertTrue(library.applyDatabase(database))
        XCTAssertFalse(library.applyDatabase(database))
        XCTAssertEqual(library.games.first?.title, "Pokémon: Emerald Version")
        XCTAssertEqual(GameLibrary(root: library.root).games.first?.title, "Pokémon: Emerald Version")
    }

    // MARK: Covers

    func testCachedCoversAreUsedWithoutDownloading() async throws {
        let store = CoverStore(directory: folder.appendingPathComponent("Covers"), session: .failing)
        let id = "F3AE088181BF583E55DAF962A92BB46F4F1D07B7"
        try Data("cached".utf8).write(to: store.url(for: id))
        let url = try await store.cover(for: id, noIntroName: "Pokemon - Emerald Version (USA, Europe)")
        XCTAssertEqual(try Data(contentsOf: url), Data("cached".utf8))

        // A miss goes to the network, which here always fails.
        do {
            _ = try await store.cover(for: "0000000000000000000000000000000000000000", noIntroName: "Missing")
            XCTFail("expected a download error")
        } catch {}
    }

    func testOnlyRealImagesAreCached() throws {
        XCTAssertNil(CoverStore.validatedPNG(Data("<html>not found</html>".utf8)))
        // A 1×1 PNG decodes and comes back as PNG.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!
        let checked = try XCTUnwrap(CoverStore.validatedPNG(png))
        XCTAssertEqual(checked.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    // MARK: Save file names

    private func makeFolders() throws -> (saves: URL, states: URL, cheats: URL) {
        let folders = ["Saves", "States", "Cheats"].map { folder.appendingPathComponent($0) }
        for url in folders { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        return (folders[0], folders[1], folders[2])
    }

    private func contents(_ url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    func testOldSaveFilesAreRenamedToTheGamesSHA1() throws {
        let (saves, states, cheats) = try makeFolders()
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        let game = try library.add(try makeROM("rom.gba"))
        let old = [saves.appendingPathComponent("rom.sav"), saves.appendingPathComponent("rom.rtc"),
                   states.appendingPathComponent("rom.ss1"), states.appendingPathComponent("rom.ss9"),
                   cheats.appendingPathComponent("rom.json")]
        for url in old { try Data(url.lastPathComponent.utf8).write(to: url) }
        let other = states.appendingPathComponent("demo.ss1")
        try Data("demo".utf8).write(to: other)

        let moved = library.migrateSaveFiles(saves: saves, states: states, cheats: cheats)
        XCTAssertEqual(moved.count, 5)
        for url in old {
            let new = url.deletingLastPathComponent().appendingPathComponent(game.id)
                .appendingPathExtension(url.pathExtension)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertEqual(contents(new), url.lastPathComponent, "the contents are unchanged")
        }
        XCTAssertEqual(contents(other), "demo", "files of games not in the library stay")
        XCTAssertTrue(library.migrateSaveFiles(saves: saves, states: states, cheats: cheats).isEmpty,
                      "a second run does nothing")
    }

    func testMigrationNeverReplacesAnExistingFile() throws {
        let (saves, states, cheats) = try makeFolders()
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        let game = try library.add(try makeROM("rom.gba"))
        let old = saves.appendingPathComponent("rom.sav")
        let new = saves.appendingPathComponent(game.id + ".sav")
        try Data("old".utf8).write(to: old)
        try Data("new".utf8).write(to: new)

        XCTAssertTrue(library.migrateSaveFiles(saves: saves, states: states, cheats: cheats).isEmpty)
        XCTAssertEqual(contents(old), "old")
        XCTAssertEqual(contents(new), "new")
    }

    func testGamesSharingAFileNameAreNotMigrated() throws {
        let (saves, states, cheats) = try makeFolders()
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        try library.add(try makeROM("game.gba"))
        let other = folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let second = other.appendingPathComponent("game.gba")
        try FileManager.default.moveItem(at: try makeROM("second.gba", fill: 1), to: second)
        try library.add(second)
        XCTAssertEqual(library.games.count, 2)
        let old = saves.appendingPathComponent("game.sav")
        try Data("shared".utf8).write(to: old)

        XCTAssertTrue(library.migrateSaveFiles(saves: saves, states: states, cheats: cheats).isEmpty)
        XCTAssertEqual(contents(old), "shared", "the file stays where it was")
    }

    // MARK: Game Boy

    /// A Game Boy ROM: the header logo at 0x104 and the Color flag at 0x143.
    private func makeGBROM(_ name: String, colorFlag: UInt8) throws -> URL {
        var data = Data(repeating: 0, count: 0x8000)
        data.replaceSubrange(0x104..<0x10C, with: [0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B])
        data[0x143] = colorFlag
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testAddsGameBoyGamesWithTheirPlatform() throws {
        let library = GameLibrary(root: folder.appendingPathComponent("Library"))
        XCTAssertEqual(try library.add(try makeGBROM("color.gbc", colorFlag: 0x80)).platform, .gbc)
        XCTAssertEqual(try library.add(try makeGBROM("color-only.gbc", colorFlag: 0xC0)).platform, .gbc)
        XCTAssertEqual(try library.add(try makeGBROM("mono.gb", colorFlag: 0)).platform, .gb)
        XCTAssertEqual(try library.add(try makeROM("advance.gba")).platform, .gba)
        XCTAssertEqual(library.games.count, 4)
    }

    func testOldLibraryEntriesAreAdvanceGames() throws {
        let root = folder.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let json = """
            [{"id":"AB","title":"Old","fileName":"old.gba","originalPath":"/x/old.gba","gameCode":"BPEE","added":"2026-01-01T00:00:00Z"}]
            """
        try Data(json.utf8).write(to: root.appendingPathComponent("library.json"))
        XCTAssertEqual(GameLibrary(root: root).games.first?.platform, .gba)
    }

    func testPlatformDetection() {
        XCTAssertNil(GamePlatform.detect(Data(repeating: 0x41, count: 0x400), fileName: "notes.txt"))
        XCTAssertNil(GamePlatform.detect(Data(repeating: 0, count: 0x40), fileName: "tiny.gb"))
        XCTAssertEqual(GamePlatform.fromExtension("a.GBC"), .gbc)
        XCTAssertEqual(GamePlatform.fromExtension("a.gb"), .gb)
        XCTAssertNil(GamePlatform.fromExtension("a.zip"))
    }

    func testCoverAddressesFollowThePlatform() {
        XCTAssertTrue(CoverStore.remoteURL(for: "Game (USA)", platform: .gbc).absoluteString.contains("Nintendo_-_Game_Boy_Color"))
        XCTAssertTrue(CoverStore.remoteURL(for: "Game (USA)", platform: .gb).absoluteString.contains("Nintendo_-_Game_Boy/"))
        XCTAssertTrue(CoverStore.remoteURL(for: "Game (USA)").absoluteString.contains("Nintendo_-_Game_Boy_Advance"))
    }

    func testAnOldIndexIsDownloadedAgain() throws {
        let index = folder.appendingPathComponent("old-games.json")
        try Data(#"{"ABCDEF":{"title":"T","noIntroName":"N"}}"#.utf8).write(to: index)
        XCTAssertThrowsError(try GameDatabase.load(from: index))
    }
}

private extension URLSession {
    /// A session whose requests all fail, to prove nothing was downloaded.
    static var failing: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FailingProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class FailingProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
