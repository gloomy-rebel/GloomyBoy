import Foundation
import GloomyBoyCore
import GloomyBoyColorCore
import GloomyBoyLibrary

/// What the app needs from a console, so one session can run a Game Boy Advance or a Game Boy
/// Color game. Every method is called on the emulation thread, except the properties of the
/// screen, which never change.
protocol EmulationCore: AnyObject {
    var screenWidth: Int { get }
    var screenHeight: Int { get }
    var framesPerSecond: Double { get }
    var audio: AudioRingBuffer { get }
    var framebuffer: UnsafePointer<UInt32> { get }
    var audioMuted: Bool { get set }

    func runFrame()
    func reset()
    /// The shared buttons: the Game Boy has no L and R, so they are ignored there.
    func setButtons(_ buttons: GBAButtons)
    func saveState() -> [UInt8]
    func loadState(_ data: [UInt8]) throws
    /// Applies the cheat texts that parse; the rest are ignored.
    func setCheats(_ codes: [String])

    /// Battery save data to load before the game starts.
    func loadSave(_ data: [UInt8])
    /// The battery save if the game changed it since the last call, else nil.
    func takeChangedSave() -> [UInt8]?
    /// The real-time clock's data, for games that have one.
    func loadClock(_ data: [UInt8])
    func takeChangedClock() -> [UInt8]?
}

/// The Game Boy Advance.
final class AdvanceCore: EmulationCore {
    let gba: GBA
    let screenWidth = PPU.width
    let screenHeight = PPU.height
    let framesPerSecond = GBA.framesPerSecond
    private var lastClock: [UInt8]?

    init(romURL: URL, biosURL: URL?, showBootLogo: Bool, audio: AudioRingBuffer) throws {
        let cart = try Cartridge(url: romURL)
        let bios = try biosURL.map { try BIOSImage.load(url: $0) }
        gba = try GBA(cartridge: cart, bios: bios, skipBootLogo: !showBootLogo, audio: audio)
    }

    var audio: AudioRingBuffer { gba.audio }
    var framebuffer: UnsafePointer<UInt32> { gba.framebuffer }
    var audioMuted: Bool {
        get { gba.audioMuted }
        set { gba.audioMuted = newValue }
    }

    func runFrame() { gba.runFrame() }
    func reset() { gba.reset() }
    func setButtons(_ buttons: GBAButtons) { gba.setButtons(buttons) }
    func saveState() -> [UInt8] { gba.saveState() }
    func loadState(_ data: [UInt8]) throws { try gba.loadState(data) }
    func setCheats(_ codes: [String]) { gba.cheats = codes.compactMap { try? CheatCode($0) } }

    func loadSave(_ data: [UInt8]) { gba.cartridge.backup?.load(data) }
    func takeChangedSave() -> [UInt8]? {
        guard let backup = gba.cartridge.backup, backup.dirty else { return nil }
        backup.dirty = false
        return backup.saveData
    }

    func loadClock(_ data: [UInt8]) {
        gba.cartridge.gpio?.rtc.loadPersistentData(data)
        lastClock = gba.cartridge.gpio?.rtc.persistentData
    }

    func takeChangedClock() -> [UInt8]? {
        guard let data = gba.cartridge.gpio?.rtc.persistentData, data != lastClock else { return nil }
        lastClock = data
        return data
    }
}

/// The Game Boy and Game Boy Color.
final class HandheldCore: EmulationCore {
    let gb: GameBoy
    let screenWidth = GameBoy.screenWidth
    let screenHeight = GameBoy.screenHeight
    let framesPerSecond = GameBoy.framesPerSecond
    private var lastClock: [UInt8]?

    init(romURL: URL, audio: AudioRingBuffer) throws {
        gb = GameBoy(cartridge: try GBCartridge(url: romURL), audio: audio)
    }

    var audio: AudioRingBuffer { gb.audio }
    var framebuffer: UnsafePointer<UInt32> { gb.framebuffer }
    var audioMuted: Bool {
        get { gb.audioMuted }
        set { gb.audioMuted = newValue }
    }

    func runFrame() { gb.runFrame() }
    func reset() { gb.reset() }
    func setButtons(_ buttons: GBAButtons) {
        // The eight shared buttons have the same bit positions on both consoles.
        gb.setButtons(GBButtons(rawValue: UInt8(truncatingIfNeeded: buttons.rawValue)))
    }
    func saveState() -> [UInt8] { gb.saveState() }
    func loadState(_ data: [UInt8]) throws { try gb.loadState(data) }
    func setCheats(_ codes: [String]) {
        gb.cheats = codes.flatMap { CheatSupport.lines(of: $0) }.compactMap { try? GameSharkCode($0) }
    }

    func loadSave(_ data: [UInt8]) { gb.cartridge.loadRAM(data) }
    func takeChangedSave() -> [UInt8]? {
        let cart = gb.cartridge
        guard cart.hasBattery, cart.ramDirty else { return nil }
        cart.ramDirty = false
        return cart.ram
    }

    func loadClock(_ data: [UInt8]) {
        gb.cartridge.clock?.loadPersistentData(data)
        lastClock = gb.cartridge.clock?.persistentData
    }

    func takeChangedClock() -> [UInt8]? {
        guard let data = gb.cartridge.clock?.persistentData, data != lastClock else { return nil }
        lastClock = data
        return data
    }
}

/// Cheat code rules that depend on the console.
enum CheatSupport {
    static func lines(of code: String) -> [String] {
        code.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// The kinds of code a console accepts, for the hint under the list.
    static func note(for platform: GamePlatform) -> String {
        platform == .gba ? "CodeBreaker, GameShark and Action Replay codes" : "GameShark codes, eight hex digits like 01FF16D0"
    }

    /// Checks a code and says what it is, or throws what is wrong with it.
    static func describe(_ code: String, platform: GamePlatform) throws -> String {
        if platform == .gba { return "\(try CheatCode(code).format.name) code" }
        let lines = lines(of: code)
        for line in lines { _ = try GameSharkCode(line) }
        return lines.count == 1 ? "GameShark code" : "\(lines.count) GameShark codes"
    }
}
