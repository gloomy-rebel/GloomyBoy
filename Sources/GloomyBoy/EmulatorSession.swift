import GloomyBoyCore
import GloomyBoyLibrary
import Foundation
import Synchronization

/// Latest finished frame, shared between the emulation thread and the renderer.
final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    let width: Int
    let height: Int
    private let pixels: UnsafeMutablePointer<UInt32>
    private var sequence = 0

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = .allocate(capacity: width * height)
        pixels.initialize(repeating: 0xFF00_0000, count: width * height)
    }
    deinit { pixels.deallocate() }

    func publish(_ source: UnsafePointer<UInt32>) {
        lock.lock()
        pixels.update(from: source, count: width * height)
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

/// One running game: owns its console, runs it on a dedicated thread, and handles save files.
final class EmulatorSession: @unchecked Sendable {
    let core: EmulationCore
    let platform: GamePlatform
    let romURL: URL
    let frames: FrameStore
    /// The name shown in window titles, e.g. "Pokémon: Emerald Version".
    let displayTitle: String
    /// Names the save, clock, state and cheat files: the ROM's SHA-1, so they follow the game
    /// whatever its file is called.
    let fileKey: String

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
    private let ioQueue = DispatchQueue(label: "rebel.gloomy.GloomyBoy.saves", qos: .utility)

    init(romURL: URL, platform: GamePlatform, fileKey: String, displayTitle: String? = nil, biosURL: URL?, showBootLogo: Bool, audio: AudioRingBuffer) throws {
        self.romURL = romURL
        self.platform = platform
        self.fileKey = fileKey
        self.displayTitle = displayTitle ?? romURL.deletingPathExtension().lastPathComponent
        switch platform {
        case .gba: core = try AdvanceCore(romURL: romURL, biosURL: biosURL, showBootLogo: showBootLogo, audio: audio)
        case .gb, .gbc: core = try HandheldCore(romURL: romURL, audio: audio)
        }
        frames = FrameStore(width: core.screenWidth, height: core.screenHeight)

        saveURL = Settings.supportDirectory("Saves").appendingPathComponent(fileKey + ".sav")
        stateBase = Settings.supportDirectory("States").appendingPathComponent(fileKey)
        if let data = try? Data(contentsOf: saveURL) { core.loadSave([UInt8](data)) }
        // The clock's mode and the time a game set live next to the save, as on a real cartridge.
        if let data = try? Data(contentsOf: rtcURL) { core.loadClock([UInt8](data)) }

        if let data = try? Data(contentsOf: cheatsURL),
           let saved = try? JSONDecoder().decode([CheatEntry].self, from: data) {
            cheats = saved
            core.setCheats(Self.compile(saved))
        }
    }

    // MARK: - Cheats (main thread)

    /// The game's cheat list. Setting it saves the list and applies the enabled cheats.
    var cheats: [CheatEntry] = [] {
        didSet {
            guard cheats != oldValue else { return }
            let compiled = Self.compile(cheats)
            perform { [self] in core.setCheats(compiled) }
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
    private static func compile(_ entries: [CheatEntry]) -> [String] {
        entries.filter(\.enabled).map(\.code)
    }

    private var rtcURL: URL { saveURL.deletingPathExtension().appendingPathExtension("rtc") }
    private var cheatsURL: URL {
        Settings.supportDirectory("Cheats").appendingPathComponent(fileKey + ".json")
    }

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

    func reset() { perform { [self] in core.reset(); message("Reset") } }

    func saveState(slot: Int) {
        perform { [self] in
            let data = Data(core.saveState())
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
                try core.loadState([UInt8](data))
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
        thread.name = "GloomyBoy emulation"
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
        let frameNanos = 1e9 / core.framesPerSecond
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
            core.setButtons(GBAButtons(rawValue: buttons.load(ordering: .relaxed)))
            core.audioMuted = ff
            core.runFrame()
            frames.publish(core.framebuffer)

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
                let fill = core.audio.available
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
        if let data = core.takeChangedClock() {
            let url = rtcURL
            let write = { try? Data(data).write(to: url, options: .atomic) }
            if sync { _ = ioQueue.sync(execute: write) } else { ioQueue.async { _ = write() } }
        }
        guard let bytes = core.takeChangedSave() else { return }
        let data = Data(bytes)
        let url = saveURL
        let write = {
            do { try data.write(to: url, options: .atomic) } catch { self.message("Could not write save: \(error.localizedDescription)") }
        }
        if sync { ioQueue.sync(execute: write) } else { ioQueue.async(execute: write) }
    }
}
