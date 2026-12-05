import AdvanceCore
import Foundation
import Synchronization

/// Latest finished frame, shared between the emulation thread and the renderer.
final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: PPU.width * PPU.height)
    private var sequence = 0

    init() { pixels.initialize(repeating: 0xFF00_0000, count: PPU.width * PPU.height) }
    deinit { pixels.deallocate() }

    func publish(_ source: UnsafePointer<UInt32>) {
        lock.lock()
        pixels.update(from: source, count: PPU.width * PPU.height)
        sequence += 1
        lock.unlock()
    }

    /// Calls `body` with the frame when it is newer than `since`; returns the current sequence.
    func read(since: Int, _ body: (UnsafePointer<UInt32>) -> Void) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if sequence != since { body(pixels) }
        return sequence
    }
}

/// One running game: owns the GBA, runs it on a dedicated thread, and handles save files.
final class EmulatorSession: @unchecked Sendable {
    let gba: GBA
    let romURL: URL
    let frames = FrameStore()
    /// The name shown in window titles, e.g. "Pokémon: Emerald Version".
    let displayTitle: String
    /// The ROM's file name without its extension; it names the save, state and cheat files.
    var fileKey: String { romURL.deletingPathExtension().lastPathComponent }

    /// Called on the main queue with short status messages.
    var onMessage: ((String) -> Void)?

    private let saveURL: URL
    private let stateBase: URL
    private let buttons = Atomic<UInt16>(0)
    private let fastForwardFlag = Atomic<Bool>(false)
    private let pausedFlag = Atomic<Bool>(false)
    private let runningFlag = Atomic<Bool>(false)
    private let speedSetting = Atomic<Int>(4)
    private let commandLock = NSLock()
    private var commands: [() -> Void] = []
    private let finished = DispatchSemaphore(value: 0)
    private let ioQueue = DispatchQueue(label: "rebel.gloomy.SwiftAdvance.saves", qos: .utility)

    init(romURL: URL, displayTitle: String? = nil, biosURL: URL?, showBootLogo: Bool, audio: AudioRingBuffer) throws {
        self.romURL = romURL
        self.displayTitle = displayTitle ?? romURL.deletingPathExtension().lastPathComponent
        let cart = try Cartridge(url: romURL)
        let bios = try biosURL.map { try BIOSImage.load(url: $0) }
        gba = try GBA(cartridge: cart, bios: bios, skipBootLogo: !showBootLogo, audio: audio)

        let name = romURL.deletingPathExtension().lastPathComponent
        saveURL = Settings.supportDirectory("Saves").appendingPathComponent(name + ".sav")
        stateBase = Settings.supportDirectory("States").appendingPathComponent(name)
        if let backup = cart.backup, let data = try? Data(contentsOf: saveURL) {
            backup.load([UInt8](data))
        }
        // The clock's mode and the time a game set live next to the save, as on a real cartridge.
        if let rtc = cart.gpio?.rtc, let data = try? Data(contentsOf: rtcURL) {
            rtc.loadPersistentData([UInt8](data))
        }
        lastRTCData = cart.gpio?.rtc.persistentData

        if let data = try? Data(contentsOf: cheatsURL),
           let saved = try? JSONDecoder().decode([CheatEntry].self, from: data) {
            cheats = saved
            gba.cheats = Self.compile(saved)
        }
    }

    // MARK: - Cheats (main thread)

    /// The game's cheat list. Setting it saves the list and applies the enabled cheats.
    var cheats: [CheatEntry] = [] {
        didSet {
            guard cheats != oldValue else { return }
            let compiled = Self.compile(cheats)
            perform { [self] in gba.cheats = compiled }
            let url = cheatsURL
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(cheats) else { return }
            ioQueue.async {
                do { try data.write(to: url, options: .atomic) } catch { self.message("Could not save cheats: \(error.localizedDescription)") }
            }
        }
    }

    /// The enabled cheats that parse; the Cheats window only saves valid codes.
    private static func compile(_ entries: [CheatEntry]) -> [CheatCode] {
        entries.filter(\.enabled).compactMap { try? CheatCode($0.code) }
    }

    private var rtcURL: URL { saveURL.deletingPathExtension().appendingPathExtension("rtc") }
    private var cheatsURL: URL {
        Settings.supportDirectory("Cheats").appendingPathComponent(fileKey + ".json")
    }
    private var lastRTCData: [UInt8]?

    // MARK: - Controls (any thread)

    var paused: Bool {
        get { pausedFlag.load(ordering: .relaxed) }
        set { pausedFlag.store(newValue, ordering: .relaxed) }
    }

    var fastForward: Bool {
        get { fastForwardFlag.load(ordering: .relaxed) }
        set { fastForwardFlag.store(newValue, ordering: .relaxed) }
    }

    /// Multiplier while fast-forwarding; 0 = as fast as possible.
    var fastForwardSpeed: Int {
        get { speedSetting.load(ordering: .relaxed) }
        set { speedSetting.store(newValue, ordering: .relaxed) }
    }

    func setButtons(_ b: GBAButtons) { buttons.store(b.rawValue, ordering: .relaxed) }

    /// Runs `block` on the emulation thread between frames.
    func perform(_ block: @escaping () -> Void) {
        commandLock.lock()
        commands.append(block)
        commandLock.unlock()
    }

    func reset() { perform { [self] in gba.reset(); message("Reset") } }

    func saveState(slot: Int) {
        perform { [self] in
            let data = Data(gba.saveState())
            let url = stateURL(slot)
            ioQueue.async {
                do {
                    try data.write(to: url, options: .atomic)
                    self.message("Saved state \(slot)")
                } catch {
                    self.message("Could not save state: \(error.localizedDescription)")
                }
            }
        }
    }

    func loadState(slot: Int) {
        perform { [self] in
            guard let data = try? Data(contentsOf: stateURL(slot)) else {
                message("State \(slot) is empty")
                return
            }
            do {
                try gba.loadState([UInt8](data))
                message("Loaded state \(slot)")
            } catch {
                message("Could not load state \(slot): \(error)")
            }
        }
    }

    func hasState(slot: Int) -> Bool { FileManager.default.fileExists(atPath: stateURL(slot).path) }

    private func stateURL(_ slot: Int) -> URL {
        stateBase.appendingPathExtension("ss\(slot)")
    }

    private func message(_ text: String) {
        DispatchQueue.main.async { self.onMessage?(text) }
    }

    // MARK: - Thread

    func start() {
        runningFlag.store(true, ordering: .relaxed)
        let thread = Thread { [self] in run() }
        thread.name = "SwiftAdvance emulation"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Stops the thread and writes the save file. Blocks until done.
    func stop() {
        guard runningFlag.exchange(false, ordering: .relaxed) else { return }
        finished.wait()
        writeSave(sync: true)
    }

    private func drainCommands() {
        commandLock.lock()
        let pending = commands
        commands.removeAll()
        commandLock.unlock()
        pending.forEach { $0() }
    }

    private func run() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func now() -> UInt64 { mach_absolute_time() }
        func ticks(_ nanoseconds: Double) -> UInt64 {
            UInt64(nanoseconds * Double(timebase.denom) / Double(timebase.numer))
        }
        let frameNanos = 1e9 / GBA.framesPerSecond
        var next = now()
        var framesSinceSave = 0

        while runningFlag.load(ordering: .relaxed) {
            drainCommands()
            if paused {
                Thread.sleep(forTimeInterval: 0.01)
                next = now()
                continue
            }

            let ff = fastForward
            gba.setButtons(GBAButtons(rawValue: buttons.load(ordering: .relaxed)))
            gba.audioMuted = ff
            gba.runFrame()
            frames.publish(gba.framebuffer)

            framesSinceSave += 1
            if framesSinceSave >= 60 {
                framesSinceSave = 0
                writeSave(sync: false)
            }

            // Pace to real time. Audio fill nudges the rate so the buffer neither drains nor grows.
            let speed = ff ? fastForwardSpeed : 1
            if speed == 0 { next = now(); continue }
            var duration = frameNanos / Double(speed)
            if !ff {
                let fill = gba.audio.available
                if fill < 1200 { duration *= 0.99 } else if fill > 3200 { duration *= 1.01 }
            }
            next &+= ticks(duration)
            let current = now()
            if next + ticks(100_000_000) < current {
                next = current // far behind (e.g. after a stall): don't try to catch up
            } else if next > current {
                mach_wait_until(next)
            }
        }
        finished.signal()
    }

    // MARK: - Battery saves

    /// Writes the save file if the game changed it. Called on the emulation thread or after it stops.
    private func writeSave(sync: Bool) {
        if let rtc = gba.cartridge.gpio?.rtc, rtc.persistentData != lastRTCData {
            let data = rtc.persistentData
            lastRTCData = data
            let url = rtcURL
            let write = { try? Data(data).write(to: url, options: .atomic) }
            if sync { _ = ioQueue.sync(execute: write) } else { ioQueue.async { _ = write() } }
        }
        guard let backup = gba.cartridge.backup, backup.dirty else { return }
        backup.dirty = false
        let data = Data(backup.saveData)
        let url = saveURL
        let write = {
            do { try data.write(to: url, options: .atomic) } catch { self.message("Could not write save: \(error.localizedDescription)") }
        }
        if sync { ioQueue.sync(execute: write) } else { ioQueue.async(execute: write) }
    }
}
