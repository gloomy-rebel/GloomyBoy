import GloomyBoyLibrary
import GloomyBoyCore
import AppKit

/// One saved cheat. The list for a game lives in `Cheats/<rom name>.json`.
struct CheatEntry: Codable, Equatable {
    var name: String
    var code: String
    var enabled: Bool
}

/// Lists the current game's cheats; add, edit, delete and switch them on and off.
final class CheatsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    var session: EmulatorSession? {
        didSet {
            if let editor = window?.attachedSheet { window?.endSheet(editor) }
            reload()
        }
    }

    private let table = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "Open a game to add cheats.")
    private let addButton = NSButton()
    private let removeButton = NSButton()
    private let editButton = NSButton(title: "Edit…", target: nil, action: nil)
    private var entries: [CheatEntry] = []

    private enum Column: String { case enabled, name, code }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 380, height: 220)
        super.init(window: window)
        buildContent()
        reload()
        window.center()
        window.setFrameAutosaveName("Cheats")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func buildContent() {
        guard let content = window?.contentView else { return }

        for (id, title, width) in [(Column.enabled, "", 24.0), (.name, "Name", 170), (.code, "Code", 280)] {
            let column = NSTableColumn(identifier: .init(id.rawValue))
            column.title = title
            column.width = width
            if id == .enabled { column.minWidth = 24; column.maxWidth = 24 }
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.style = .inset
        table.target = self
        table.doubleAction = #selector(editCheat(_:))

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        for (button, symbol, label, action) in [(addButton, "plus", "Add Cheat", #selector(addCheat(_:))),
                                                 (removeButton, "minus", "Delete Cheat", #selector(removeCheat(_:)))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.bezelStyle = .smallSquare
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.target = self
            button.action = action
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        }
        editButton.target = self
        editButton.action = #selector(editCheat(_:))
        editButton.controlSize = .small

        let note = NSTextField(labelWithString: CheatSupport.note(for: .gba))
        noteField = note
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let buttons = NSStackView(views: [addButton, removeButton, editButton, note])
        buttons.spacing = 6
        buttons.setCustomSpacing(12, after: editButton)

        for view in [scroll, emptyLabel, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    private var noteField: NSTextField?

    private func reload() {
        entries = session?.cheats ?? []
        noteField?.stringValue = CheatSupport.note(for: session?.platform ?? .gba)
        window?.title = session.map { "Cheats — \($0.displayTitle)" } ?? "Cheats"
        emptyLabel.stringValue = session == nil ? "Open a game to add cheats." : "No cheats yet. Click + to add one."
        emptyLabel.isHidden = !entries.isEmpty
        table.reloadData()
        updateButtons()
    }

    private func updateButtons() {
        addButton.isEnabled = session != nil
        removeButton.isEnabled = table.selectedRow >= 0
        editButton.isEnabled = table.selectedRow >= 0
    }

    private func commit() {
        session?.cheats = entries
        emptyLabel.isHidden = !entries.isEmpty
    }

    // MARK: Actions

    @objc private func addCheat(_ sender: Any?) {
        guard session != nil else { return }
        let next = entries.count + 1
        edit(CheatEntry(name: "Cheat \(next)", code: "", enabled: true), isNew: true) { [self] entry in
            entries.append(entry)
            commit()
            table.reloadData()
            table.selectRowIndexes([entries.count - 1], byExtendingSelection: false)
            table.scrollRowToVisible(entries.count - 1)
        }
    }

    @objc private func removeCheat(_ sender: Any?) {
        let row = table.selectedRow
        guard entries.indices.contains(row) else { return }
        entries.remove(at: row)
        commit()
        table.removeRows(at: [row], withAnimation: .effectFade)
        updateButtons()
    }

    @objc private func editCheat(_ sender: Any?) {
        // A double-click lands on the clicked row; the Edit button uses the selection.
        let row = sender as? NSTableView === table ? table.clickedRow : table.selectedRow
        guard entries.indices.contains(row) else { return }
        edit(entries[row], isNew: false) { [self] entry in
            entries[row] = entry
            commit()
            table.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(0..<table.numberOfColumns))
        }
    }

    @objc private func toggleCheat(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard entries.indices.contains(row) else { return }
        entries[row].enabled = sender.state == .on
        commit()
    }

    private func edit(_ entry: CheatEntry, isNew: Bool, completion: @escaping (CheatEntry) -> Void) {
        guard let window else { return }
        let editor = CheatEditor(entry: entry, isNew: isNew, platform: session?.platform ?? .gba)
        window.beginSheet(editor.panel) { response in
            if response == .OK { completion(editor.result) }
            _ = editor // keep the editor alive while the sheet is up
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }) else { return nil }
        let entry = entries[row]
        switch id {
        case .enabled:
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCheat(_:)))
            box.state = entry.enabled ? .on : .off
            box.setAccessibilityLabel("Enable \(entry.name)")
            return box
        case .name, .code:
            let cell = tableView.makeView(withIdentifier: tableColumn!.identifier, owner: nil) as? NSTableCellView ?? makeCell(id)
            if id == .name {
                cell.textField?.stringValue = entry.name
            } else {
                cell.textField?.stringValue = CheatEditor.lines(of: entry.code).joined(separator: "  ·  ")
                cell.textField?.toolTip = entry.code
            }
            return cell
        }
    }

    private func makeCell(_ id: Column) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = .init(id.rawValue)
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        if id == .code { field.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }
}

/// The sheet that edits one cheat: a name, and the code checked as it is typed.
private final class CheatEditor: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    let panel: NSPanel
    private(set) var result: CheatEntry
    private let nameField = NSTextField()
    private let codeView = NSTextView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)

    private let platform: GamePlatform

    static func lines(of code: String) -> [String] { CheatSupport.lines(of: code) }

    init(entry: CheatEntry, isNew: Bool, platform: GamePlatform) {
        result = entry
        self.platform = platform
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        build(isNew: isNew)
        nameField.stringValue = entry.name
        codeView.string = entry.code
        validate()
    }

    private func build(isNew: Bool) {
        let content = panel.contentView!

        let title = NSTextField(labelWithString: isNew ? "Add Cheat" : "Edit Cheat")
        title.font = .boldSystemFont(ofSize: 13)

        nameField.placeholderString = "Name"
        nameField.delegate = self

        codeView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        codeView.isRichText = false
        codeView.allowsUndo = true
        codeView.isAutomaticQuoteSubstitutionEnabled = false
        codeView.isAutomaticDashSubstitutionEnabled = false
        codeView.isAutomaticTextReplacementEnabled = false
        codeView.isAutomaticSpellingCorrectionEnabled = false
        codeView.isContinuousSpellCheckingEnabled = false
        codeView.textContainerInset = NSSize(width: 4, height: 4)
        codeView.delegate = self
        codeView.setAccessibilityLabel("Code")
        let scroll = NSScrollView()
        scroll.documentView = codeView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        codeView.autoresizingMask = [.width]
        codeView.isVerticallyResizable = true
        codeView.textContainer?.widthTracksTextView = true

        let hint = NSTextField(wrappingLabelWithString: platform == .gba
            ? "One code per line: XXXXXXXX YYYY (CodeBreaker) or XXXXXXXX YYYYYYYY (GameShark v1/v2 or Action Replay MAX, told apart automatically). Lines starting with # are comments."
            : "One GameShark code per line: eight hex digits, like 01FF16D0. Lines starting with # are comments.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        status.font = .systemFont(ofSize: 11)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(save(_:))
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = .command
        saveButton.toolTip = "Save (⌘Return)"
        let buttons = NSStackView(views: [cancel, saveButton])

        for view in [title, nameField, scroll, hint, status, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let m: CGFloat = 20
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: m),
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            nameField.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 10),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            hint.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            status.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 6),
            buttons.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 14),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -m),
            cancel.widthAnchor.constraint(equalTo: saveButton.widthAnchor),
            saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])
        for view in [nameField, scroll, hint, status] as [NSView] {
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m).isActive = true
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m).isActive = true
        }
        panel.initialFirstResponder = isNew ? codeView : nameField
    }

    /// Parses the code and shows what's wrong; Save works only for a valid code.
    private func validate() {
        let code = codeView.string
        if Self.lines(of: code).isEmpty {
            status.stringValue = "Type or paste a code."
            status.textColor = .secondaryLabelColor
            saveButton.isEnabled = false
            return
        }
        do {
            status.stringValue = "✓ \(try CheatSupport.describe(code, platform: platform))"
            status.textColor = .systemGreen
            saveButton.isEnabled = true
        } catch {
            status.stringValue = "\(error)"
            status.textColor = .systemRed
            saveButton.isEnabled = false
        }
    }

    func textDidChange(_ notification: Notification) { validate() }
    func controlTextDidChange(_ obj: Notification) { validate() }

    @objc private func save(_ sender: Any?) {
        guard saveButton.isEnabled else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        result.name = name.isEmpty ? "Untitled Cheat" : name
        result.code = codeView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        panel.sheetParent?.endSheet(panel, returnCode: .OK)
    }

    @objc private func cancel(_ sender: Any?) {
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }
}
