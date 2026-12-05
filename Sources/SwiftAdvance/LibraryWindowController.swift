import AdvanceLibrary
import AppKit
import UniformTypeIdentifiers

/// The game library: a grid of covers with a context menu to open, pause, stop and delete games.
final class LibraryWindowController: NSWindowController, NSCollectionViewDataSource, NSMenuDelegate, NSToolbarDelegate {
    var onPlay: ((LibraryGame) -> Void)?
    var onTogglePause: (() -> Void)?
    var onStop: (() -> Void)?
    var onDelete: ((LibraryGame) -> Void)?
    /// Files chosen with + or dropped on the window.
    var onAdd: (([URL]) -> Void)?

    private let library: GameLibrary
    private let grid = GameGridView()
    private let emptyLabel = NSTextField(labelWithString: "Drop Game Boy Advance games here or click +")
    private var games: [LibraryGame] = []
    private var images: [String: NSImage] = [:]
    private var runningID: String?
    private var paused = false
    private static let addItem = NSToolbarItem.Identifier("add")

    init(library: GameLibrary) {
        self.library = library
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Library"
        window.contentMinSize = NSSize(width: 420, height: 320)
        super.init(window: window)

        let content = DropView()
        content.onDrop = { [weak self] urls in self?.onAdd?(urls) }

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 168, height: 222)
        layout.minimumInteritemSpacing = 12
        layout.minimumLineSpacing = 16
        layout.sectionInset = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.backgroundColors = [.windowBackgroundColor]
        grid.dataSource = self
        grid.register(GameItem.self, forItemWithIdentifier: GameItem.identifier)
        grid.onDoubleClick = { [weak self] index in self?.play(at: index) }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        grid.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 15, weight: .medium)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        window.contentView = content

        let toolbar = NSToolbar(identifier: "Library")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        window.setFrameAutosaveName("LibraryWindow")
        if window.frame.origin == .zero { window.center() }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: State

    /// Re-reads the library's games and covers.
    func reload() {
        games = library.games.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        var images: [String: NSImage] = [:]
        for game in games {
            if let url = library.covers.cachedCover(for: game.id), let image = NSImage(contentsOf: url) {
                images[game.id] = image
            } else {
                images[game.id] = Self.placeholder(title: game.title)
            }
        }
        self.images = images
        emptyLabel.isHidden = !games.isEmpty
        grid.reloadData()
    }

    /// Shows which game is running and whether it is paused.
    func setRunning(_ id: String?, paused: Bool) {
        runningID = id
        self.paused = paused
        for case let item as GameItem in grid.visibleItems() {
            guard let index = grid.indexPath(for: item), index.item < games.count else { continue }
            item.badge = badge(for: games[index.item])
        }
    }

    private func badge(for game: LibraryGame) -> String? {
        guard game.id == runningID else { return nil }
        return paused ? "Paused" : "Playing"
    }

    // MARK: Collection view

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { games.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GameItem.identifier, for: indexPath) as! GameItem
        let game = games[indexPath.item]
        item.configure(title: game.title, image: images[game.id], badge: badge(for: game))
        return item
    }

    private var selectedGame: LibraryGame? {
        guard let index = grid.selectionIndexPaths.first, index.item < games.count else { return nil }
        return games[index.item]
    }

    private func play(at index: IndexPath) {
        guard index.item < games.count else { return }
        onPlay?(games[index.item])
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let game = selectedGame else {
            menu.addItem(menuItem("Add Games…", #selector(addGames(_:))))
            return
        }
        let running = game.id == runningID
        menu.addItem(menuItem("Open", #selector(openSelected(_:))))
        menu.addItem(menuItem(running && paused ? "Resume" : "Pause", #selector(pauseSelected(_:)), enabled: running))
        menu.addItem(menuItem("Stop", #selector(stopSelected(_:)), enabled: running))
        menu.addItem(.separator())
        let original = FileManager.default.fileExists(atPath: game.originalPath)
        menu.addItem(menuItem("Show Original in Finder", #selector(showOriginal(_:)), enabled: original))
        menu.addItem(.separator())
        menu.addItem(menuItem("Delete from Library…", #selector(deleteSelected(_:))))
    }

    private func menuItem(_ title: String, _ action: Selector, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        return item
    }

    @objc private func openSelected(_ sender: Any?) { selectedGame.map { onPlay?($0) } }
    @objc private func pauseSelected(_ sender: Any?) { onTogglePause?() }
    @objc private func stopSelected(_ sender: Any?) { onStop?() }

    @objc private func showOriginal(_ sender: Any?) {
        guard let game = selectedGame else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: game.originalPath)])
    }

    @objc private func deleteSelected(_ sender: Any?) {
        guard let game = selectedGame, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Delete “\(game.title)” from the Library?"
        alert.informativeText = "This removes SwiftAdvance's copy of the game. Your original file, your saves and the game's cover stay where they are."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.onDelete?(game) }
        }
    }

    @objc func addGames(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose Game Boy Advance ROMs to add to the Library"
        panel.prompt = "Add"
        var types: [UTType] = [.data]
        if let gba = UTType(filenameExtension: "gba") { types.insert(gba, at: 0) }
        panel.allowedContentTypes = types
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.onAdd?(panel.urls) }
        }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.addItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.addItem] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.addItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = "Add Games"
        item.toolTip = "Add games to the Library"
        item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add Games")
        item.isBordered = true
        item.target = self
        item.action = #selector(addGames(_:))
        return item
    }

    // MARK: Placeholder cover

    /// A plain cover with the game's title, for games without box art.
    static func placeholder(title: String) -> NSImage {
        NSImage(size: NSSize(width: 300, height: 300), flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 6, dy: 6), xRadius: 18, yRadius: 18)
            NSGradient(starting: NSColor(calibratedRed: 0.30, green: 0.25, blue: 0.62, alpha: 1),
                       ending: NSColor(calibratedRed: 0.14, green: 0.12, blue: 0.32, alpha: 1))?.draw(in: shape, angle: -90)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let label = NSAttributedString(string: "GBA", attributes: [
                .font: NSFont.systemFont(ofSize: 30, weight: .heavy), .foregroundColor: NSColor.white.withAlphaComponent(0.35),
                .paragraphStyle: style])
            label.draw(in: NSRect(x: 0, y: rect.height - 70, width: rect.width, height: 44))
            let name = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 26, weight: .bold), .foregroundColor: NSColor.white, .paragraphStyle: style])
            name.draw(with: NSRect(x: 24, y: 40, width: rect.width - 48, height: rect.height - 130),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
    }
}

// MARK: - Grid pieces

/// The collection view: a double-click plays, and a right-click selects the game under the pointer.
private final class GameGridView: NSCollectionView {
    var onDoubleClick: ((IndexPath) -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let index = indexPathForItem(at: point) { onDoubleClick?(index) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let index = indexPathForItem(at: point) {
            selectionIndexPaths = [index]
        } else {
            selectionIndexPaths = []
        }
        return menu
    }
}

/// One game: its cover, its title and, for the running game, a "Playing" or "Paused" badge.
private final class GameItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("GameItem")

    private let cover = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")

    var badge: String? {
        didSet {
            badgeLabel.stringValue = badge.map { "  \($0)  " } ?? ""
            badgeLabel.isHidden = badge == nil
            badgeLabel.backgroundColor = badge == "Paused" ? .systemOrange : .systemGreen
        }
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 10

        cover.imageScaling = .scaleProportionallyUpOrDown
        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.wantsLayer = true
        cover.layer?.shadowOpacity = 0.25
        cover.layer?.shadowRadius = 4
        cover.layer?.shadowOffset = NSSize(width: 0, height: -2)

        titleLabel.alignment = .center
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.preferredMaxLayoutWidth = 156
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.font = .systemFont(ofSize: 10, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.drawsBackground = true
        badgeLabel.backgroundColor = .systemGreen
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.cornerRadius = 4
        badgeLabel.layer?.masksToBounds = true
        badgeLabel.isHidden = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        for view in [cover, titleLabel, badgeLabel] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            cover.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            cover.widthAnchor.constraint(equalToConstant: 152),
            cover.heightAnchor.constraint(equalToConstant: 152),
            titleLabel.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            badgeLabel.topAnchor.constraint(equalTo: cover.topAnchor, constant: 6),
            badgeLabel.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -6),
        ])
        view = root
    }

    func configure(title: String, image: NSImage?, badge: String?) {
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        cover.image = image
        self.badge = badge
        view.setAccessibilityLabel(title)
    }

    override var isSelected: Bool {
        didSet { view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : nil }
    }
}

/// Accepts files dropped onto the library.
private final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { urls(sender).isEmpty ? [] : .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let dropped = urls(sender)
        guard !dropped.isEmpty else { return false }
        onDrop?(dropped)
        return true
    }
}
