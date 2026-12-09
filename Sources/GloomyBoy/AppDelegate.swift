import GloomyBoyCore
import GloomyBoyLibrary
import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let audio = AudioOutput()
    private let input = InputController()
    private var windowController: EmulatorWindowController!
    private var preferences: PreferencesWindowController?
    private var cheatsWindow: CheatsWindowController?
    private var session: EmulatorSession?
    private let recentMenu = NSMenu(title: "Open Recent")
    private var currentSlot = 1
    private var fastForwardToggled = false
    private var fastForwardHeld = false
    private var pendingOpen: URL?
    private var library: GameLibrary!
    private var libraryWindow: LibraryWindowController!
    private var database: GameDatabase?
    private var databaseLoading = false
    private var coverFetches = Set<String>()
    /// The library game that is running.
    private var currentGameID: String?

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
        windowController = EmulatorWindowController(input: input)
        windowController.gameView.onOpenFile = { [weak self] url in self?.open(url) }
        windowController.onClose = { [weak self] in self?.stopSession() }
        setUpLibrary()
        input.onChange = { [weak self] buttons, ff in
            guard let self else { return }
            session?.setButtons(buttons)
            fastForwardHeld = ff
            updateFastForward()
        }
        NSApp.activate()
        if let url = pendingOpen { open(url) } else { libraryWindow.showWindow(nil) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        if windowController == nil { pendingOpen = url } else { open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        session?.stop()
        audio.stop()
    }

    // MARK: Opening games

    /// Opens a ROM: adds it to the library (copying it) and plays the library's copy.
    func open(_ url: URL) {
        let game: LibraryGame
        if let existing = library.game(atCopy: url) {
            game = existing
        } else {
            do {
                game = try library.add(url, database: database)
            } catch {
                showError("Could not open “\(url.lastPathComponent)”.", error)
                return
            }
            libraryChanged()
        }
        play(game)
    }

    private func play(_ game: LibraryGame) {
        var romURL = library.romURL(for: game)
        if !FileManager.default.fileExists(atPath: romURL.path) {
            // The copy went missing; take the original again if it is still there.
            guard let restored = try? library.add(URL(fileURLWithPath: game.originalPath), database: database) else {
                showError("“\(game.title)” could not be opened.", LibraryError.unreadable("its copy in the Library is missing"))
                return
            }
            romURL = library.romURL(for: restored)
        }
        stopSession()
        var biosURL: URL? = nil
        if let path = Settings.biosPath {
            if FileManager.default.fileExists(atPath: path) {
                biosURL = URL(fileURLWithPath: path)
            } else {
                windowController.showMessage("BIOS file not found; using the built-in BIOS")
            }
        }
        do {
            let s: EmulatorSession
            do {
                s = try EmulatorSession(romURL: romURL, platform: game.platform, fileKey: game.id, displayTitle: game.title, biosURL: biosURL, showBootLogo: Settings.showBootLogo, audio: audio.buffer)
            } catch let error as BIOSError {
                windowController.showMessage("\(error) Using the built-in BIOS.")
                s = try EmulatorSession(romURL: romURL, platform: game.platform, fileKey: game.id, displayTitle: game.title, biosURL: nil, showBootLogo: false, audio: audio.buffer)
            }
            s.onMessage = { [weak self] text in self?.windowController.showMessage(text) }
            s.fastForwardSpeed = Settings.fastForwardSpeed
            session = s
            currentGameID = game.id
            windowController.show(session: s)
            windowController.showWindow(nil)
            cheatsWindow?.session = s
            audio.buffer.clear()
            audio.start()
            s.start()
            Settings.noteRecent(romURL)
            NSDocumentController.shared.noteNewRecentDocumentURL(romURL)
        } catch {
            showError("Could not open “\(game.title)”.", error)
        }
        updateLibraryState()
    }

    private func showError(_ message: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = "\(error)"
        alert.runModal()
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Game Boy, Game Boy Color or Game Boy Advance ROM"
        var types: [UTType] = [.data]
        types.insert(contentsOf: ["gba", "gbc", "gb"].compactMap { UTType(filenameExtension: $0) }, at: 0)
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        open(URL(fileURLWithPath: path))
    }

    @objc func clearRecent(_ sender: Any?) { Settings.recentROMs = [] }

    /// Stops the running game and hides the game window.
    @objc func closeROM(_ sender: Any?) {
        guard session != nil else { return }
        stopSession()
        windowController.window?.orderOut(nil)
    }

    /// Stops the running game, leaving the game window as it is.
    private func stopSession() {
        guard let s = session else { return }
        s.stop()
        session = nil
        currentGameID = nil
        cheatsWindow?.session = nil
        fastForwardToggled = false
        windowController.show(session: nil)
        updateLibraryState()
    }

    // MARK: Library

    private func setUpLibrary() {
        library = GameLibrary(root: Settings.supportDirectory("Library"))
        // Files used to be named after the ROM file; they are now named after the game's SHA-1.
        for move in library.migrateSaveFiles(saves: Settings.supportDirectory("Saves"),
                                             states: Settings.supportDirectory("States"),
                                             cheats: Settings.supportDirectory("Cheats")) {
            NSLog("GloomyBoy: renamed %@", move)
        }
        if let saved = try? GameDatabase.load(from: databaseURL) {
            database = saved
            library.applyDatabase(saved)
        }
        libraryWindow = LibraryWindowController(library: library)
        libraryWindow.onPlay = { [weak self] game in self?.play(game) }
        libraryWindow.onTogglePause = { [weak self] in self?.togglePause(nil) }
        libraryWindow.onStop = { [weak self] in self?.closeROM(nil) }
        libraryWindow.onDelete = { [weak self] game in self?.delete(game) }
        libraryWindow.onAdd = { [weak self] urls in self?.addToLibrary(urls) }
        libraryChanged()
    }

    private var databaseURL: URL { Settings.supportDirectory("Library").appendingPathComponent("games.json") }

    @objc func showLibrary(_ sender: Any?) { libraryWindow.showWindow(nil) }

    @objc func addGamesToLibrary(_ sender: Any?) {
        libraryWindow.showWindow(nil)
        libraryWindow.addGames(nil)
    }

    private func addToLibrary(_ urls: [URL]) {
        var failures: [String] = []
        for url in urls {
            do { try library.add(url, database: database) } catch { failures.append("\(error)") }
        }
        libraryChanged()
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.messageText = failures.count == urls.count ? "No games were added." : "Some files were not added."
            alert.informativeText = failures.joined(separator: "\n")
            if let window = libraryWindow.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }

    private func delete(_ game: LibraryGame) {
        if currentGameID == game.id { closeROM(nil) }
        let copy = library.romURL(for: game).path
        library.remove(id: game.id)
        Settings.recentROMs = Settings.recentROMs.filter { $0 != copy }
        libraryChanged()
    }

    /// Refreshes the window, then fetches whatever is missing: the game database and covers.
    private func libraryChanged() {
        libraryWindow.reload()
        updateLibraryState()
        loadDatabaseIfNeeded()
        fetchMissingCovers()
    }

    private func updateLibraryState() {
        libraryWindow?.setRunning(currentGameID, paused: session?.paused ?? false)
    }

    /// Downloads the game database the first time a game needs it; on failure it is tried again
    /// the next time the library changes.
    private func loadDatabaseIfNeeded() {
        guard database == nil, !databaseLoading, !library.games.isEmpty else { return }
        databaseLoading = true
        let url = databaseURL
        Task { @MainActor in
            defer { databaseLoading = false }
            do {
                let loaded = try await GameDatabase.download(to: url)
                database = loaded
                if library.applyDatabase(loaded) { libraryWindow.reload() }
                if let id = currentGameID, let game = library.game(id: id) { windowController.window?.title = game.title }
                fetchMissingCovers()
            } catch {
                NSLog("GloomyBoy: \(error)")
            }
        }
    }

    private func fetchMissingCovers() {
        for game in library.games {
            guard let name = game.noIntroName, library.covers.cachedCover(for: game.id) == nil,
                  coverFetches.insert(game.id).inserted else { continue }
            let covers = library.covers
            let id = game.id, platform = game.platform
            Task { @MainActor in
                defer { coverFetches.remove(id) }
                do {
                    try await covers.cover(for: id, noIntroName: name, platform: platform)
                    libraryWindow.reload()
                    updateLibraryState()
                } catch {
                    NSLog("GloomyBoy: no cover for \(name): \(error)")
                }
            }
        }
    }

    // MARK: Emulation menu

    @objc func togglePause(_ sender: Any?) {
        guard let s = session else { return }
        s.paused.toggle()
        windowController.showMessage(s.paused ? "Paused" : "Resumed")
        updateLibraryState()
    }

    @objc func resetGame(_ sender: Any?) { session?.reset() }

    @objc func toggleFastForward(_ sender: Any?) {
        fastForwardToggled.toggle()
        updateFastForward()
    }

    private func updateFastForward() {
        session?.fastForward = fastForwardToggled || fastForwardHeld
    }

    @objc func saveState(_ sender: Any?) { session?.saveState(slot: currentSlot) }
    @objc func loadState(_ sender: Any?) { session?.loadState(slot: currentSlot) }

    @objc func selectSlot(_ sender: NSMenuItem) {
        currentSlot = sender.tag
        windowController.showMessage("State slot \(currentSlot)")
    }

    @objc func showCheats(_ sender: Any?) {
        if cheatsWindow == nil { cheatsWindow = CheatsWindowController() }
        cheatsWindow?.session = session
        cheatsWindow?.showWindow(nil)
    }

    // MARK: View menu

    @objc func setScale(_ sender: NSMenuItem) { windowController.setScale(sender.tag) }

    @objc func toggleSmoothing(_ sender: Any?) {
        Settings.smoothing.toggle()
        windowController.gameView.smoothing = Settings.smoothing
    }

    @objc func toggleIntegerScaling(_ sender: Any?) {
        Settings.integerScaling.toggle()
        windowController.gameView.integerScaling = Settings.integerScaling
    }

    // MARK: Settings

    @objc func showPreferences(_ sender: Any?) {
        if preferences == nil {
            let p = PreferencesWindowController(input: input)
            p.onChange = { [weak self] in
                guard let self else { return }
                input.reloadBindings()
                audio.volume = Settings.volume
                session?.fastForwardSpeed = Settings.fastForwardSpeed
            }
            preferences = p
        }
        preferences?.showWindow(nil)
    }

    // MARK: Menus

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(togglePause(_:)):
            item.state = session?.paused == true ? .on : .off
            return session != nil
        case #selector(toggleFastForward(_:)):
            item.state = fastForwardToggled ? .on : .off
            return session != nil
        case #selector(resetGame(_:)), #selector(saveState(_:)), #selector(closeROM(_:)), #selector(showCheats(_:)):
            return session != nil
        case #selector(loadState(_:)):
            return session?.hasState(slot: currentSlot) == true
        case #selector(selectSlot(_:)):
            item.state = item.tag == currentSlot ? .on : .off
            return true
        case #selector(toggleSmoothing(_:)):
            item.state = Settings.smoothing ? .on : .off
            return true
        case #selector(toggleIntegerScaling(_:)):
            item.state = Settings.integerScaling ? .on : .off
            return true
        default:
            return true
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        let recent = Settings.recentROMs.filter { FileManager.default.fileExists(atPath: $0) }
        for path in recent {
            let title = library.game(atCopy: URL(fileURLWithPath: path))?.title ?? (path as NSString).lastPathComponent
            let item = NSMenuItem(title: title, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = path
            item.toolTip = path
            item.target = self
            menu.addItem(item)
        }
        if !recent.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: recent.isEmpty ? nil : #selector(clearRecent(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.tag = tag
        return i
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(item("About GloomyBoy", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(showPreferences(_:)), ","))
        app.addItem(.separator())
        app.addItem(item("Hide GloomyBoy", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("Quit GloomyBoy", #selector(NSApplication.terminate(_:)), "q"))

        let file = NSMenu(title: "File")
        file.addItem(item("Open ROM…", #selector(openDocument(_:)), "o"))
        file.addItem(item("Add to Library…", #selector(addGamesToLibrary(_:)), "o", [.command, .shift]))
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentMenu.delegate = self
        recentItem.submenu = recentMenu
        file.addItem(recentItem)
        file.addItem(.separator())
        file.addItem(item("Close ROM", #selector(closeROM(_:)), "w", [.command, .shift]))
        file.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))

        // Text fields get cut, copy, paste, select all and undo only through these items.
        let edit = NSMenu(title: "Edit")
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Delete", #selector(NSText.delete(_:))))
        edit.addItem(.separator())
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))

        let emu = NSMenu(title: "Emulation")
        emu.addItem(item("Pause", #selector(togglePause(_:)), "p"))
        emu.addItem(item("Reset", #selector(resetGame(_:)), "r"))
        emu.addItem(item("Fast-Forward", #selector(toggleFastForward(_:)), "f"))
        emu.addItem(.separator())
        emu.addItem(item("Save State", #selector(saveState(_:)), "s"))
        emu.addItem(item("Load State", #selector(loadState(_:)), "l"))
        let slots = NSMenu(title: "State Slot")
        for n in 1...9 {
            slots.addItem(item("Slot \(n)", #selector(selectSlot(_:)), "\(n)", [.command, .option], tag: n))
        }
        let slotItem = NSMenuItem(title: "State Slot", action: nil, keyEquivalent: "")
        slotItem.submenu = slots
        emu.addItem(slotItem)
        emu.addItem(.separator())
        emu.addItem(item("Cheats…", #selector(showCheats(_:)), "c", [.command, .shift]))

        let view = NSMenu(title: "View")
        for n in 1...6 { view.addItem(item("\(n)×", #selector(setScale(_:)), "\(n)", tag: n)) }
        view.addItem(.separator())
        view.addItem(item("Integer Scaling", #selector(toggleIntegerScaling(_:))))
        view.addItem(item("Smooth Scaling", #selector(toggleSmoothing(_:))))
        view.addItem(.separator())
        view.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))

        let window = NSMenu(title: "Window")
        window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        window.addItem(.separator())
        window.addItem(item("Library", #selector(showLibrary(_:)), "l", [.command, .shift]))
        NSApp.windowsMenu = window

        for (title, menu) in [("GloomyBoy", app), ("File", file), ("Edit", edit), ("Emulation", emu), ("View", view), ("Window", window)] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            main.addItem(top)
        }
        return main
    }
}
