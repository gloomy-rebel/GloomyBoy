import AdvanceCore
import AppKit

/// Settings: keyboard and controller bindings, BIOS, audio and fast-forward.
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    var onChange: (() -> Void)?

    private let input: InputController
    private var keyButtons: [InputAction: NSButton] = [:]
    private var padButtons: [InputAction: NSButton] = [:]
    private var capturing: InputAction?
    private var capturingPad: InputAction?
    private let controllerStatus = NSTextField(labelWithString: "")
    private let leftStick = NSButton(checkboxWithTitle: "Left stick also moves", target: nil, action: nil)
    private var monitor: Any?
    private let biosLabel = NSTextField(labelWithString: "")
    private let bootLogo = NSButton(checkboxWithTitle: "Show the BIOS intro", target: nil, action: nil)
    private let volume = NSSlider(value: 0.8, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let speed = NSPopUpButton()

    init(input: InputController) {
        self.input = input
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        super.init(window: window)
        window.delegate = self
        input.onControllersChanged = { [weak self] in self?.refresh() }
        buildContent()
        refresh()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func section(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: 13)
        return label
    }

    private func note(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// Rows have one view (a section header), two (a label and a value spanning both binding
    /// columns) or three (a label, its key and its controller input).
    private func buildContent() {
        var rows: [[NSView]] = []
        func header(_ title: String) { rows.append([section(title)]) }

        header("Controls")
        rows.append([NSGridCell.emptyContentView, note("Keyboard"), note("Controller")])
        for (index, action) in InputAction.allCases.enumerated() {
            let key = NSButton(title: "", target: self, action: #selector(captureKey(_:)))
            key.bezelStyle = .rounded
            key.tag = index
            key.widthAnchor.constraint(equalToConstant: 140).isActive = true
            keyButtons[action] = key
            let pad = NSButton(title: "", target: self, action: #selector(capturePad(_:)))
            pad.bezelStyle = .rounded
            pad.tag = index
            pad.imagePosition = .imageLeading
            pad.widthAnchor.constraint(equalToConstant: 190).isActive = true
            padButtons[action] = pad
            rows.append([NSTextField(labelWithString: action.title + ":"), key, pad])
        }
        leftStick.target = self
        leftStick.action = #selector(toggleLeftStick)
        rows.append([NSGridCell.emptyContentView, leftStick])
        let resetKeys = NSButton(title: "Restore Default Keys", target: self, action: #selector(restoreKeys))
        let resetPad = NSButton(title: "Restore Default Controller Buttons", target: self, action: #selector(restorePadInputs))
        rows.append([NSGridCell.emptyContentView, NSStackView(views: [resetKeys, resetPad])])
        controllerStatus.font = .systemFont(ofSize: 11)
        controllerStatus.textColor = .secondaryLabelColor
        rows.append([NSGridCell.emptyContentView, controllerStatus])

        header("BIOS")
        biosLabel.lineBreakMode = .byTruncatingMiddle
        biosLabel.widthAnchor.constraint(equalToConstant: 260).isActive = true
        rows.append([NSTextField(labelWithString: "BIOS file:"), biosLabel])
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseBIOS))
        let clear = NSButton(title: "Use Built-in", target: self, action: #selector(clearBIOS))
        rows.append([NSGridCell.emptyContentView, NSStackView(views: [choose, clear])])
        bootLogo.target = self
        bootLogo.action = #selector(toggleBootLogo)
        rows.append([NSGridCell.emptyContentView, bootLogo])
        rows.append([NSGridCell.emptyContentView, note("BIOS changes apply the next time a game is opened.")])

        header("Emulation")
        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.widthAnchor.constraint(equalToConstant: 200).isActive = true
        rows.append([NSTextField(labelWithString: "Volume:"), volume])
        for (title, value) in [("2×", 2), ("4×", 4), ("8×", 8), ("Unlimited", 0)] {
            speed.addItem(withTitle: title)
            speed.lastItem?.tag = value
        }
        speed.target = self
        speed.action = #selector(speedChanged)
        rows.append([NSTextField(labelWithString: "Fast-forward speed:"), speed])

        let grid = NSGridView(views: rows.map { $0 + Array(repeating: NSGridCell.emptyContentView, count: 3 - $0.count) })
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        for (i, row) in rows.enumerated() {
            switch row.count {
            case 1:
                grid.row(at: i).topPadding = i == 0 ? 0 : 10
                grid.cell(atColumnIndex: 0, rowIndex: i).xPlacement = .leading
                grid.mergeCells(inHorizontalRange: NSRange(location: 0, length: 3), verticalRange: NSRange(location: i, length: 1))
            case 2:
                grid.mergeCells(inHorizontalRange: NSRange(location: 1, length: 2), verticalRange: NSRange(location: i, length: 1))
            default:
                break
            }
        }
        for column in 1...2 { grid.cell(atColumnIndex: column, rowIndex: 1).xPlacement = .center }
        grid.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        window?.contentView = content
    }

    private func refresh() {
        for (action, button) in keyButtons {
            button.title = capturing == action ? "Press a key…" : KeyNames.name(Settings.key(for: action))
        }
        let connected = !input.controllers.isEmpty
        for (action, button) in padButtons {
            button.isEnabled = connected
            button.setAccessibilityLabel(nil)
            if capturingPad == action {
                button.title = "Press a button…"
                button.image = nil
            } else if let pad = Settings.padInput(for: action) {
                let (title, symbol) = input.describe(pad)
                button.title = title
                button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            } else {
                button.title = "—"
                button.image = nil
                button.setAccessibilityLabel("Not set")
            }
        }
        let names = input.controllers.map { $0.vendorName ?? "Game controller" }
        controllerStatus.stringValue = names.isEmpty
            ? "No controller connected. Pair one in System Settings › Bluetooth."
            : ListFormatter.localizedString(byJoining: names) + (names.count == 1 ? " is connected." : " are connected.")
        leftStick.state = Settings.leftStickMoves ? .on : .off
        biosLabel.stringValue = Settings.biosPath.map { ($0 as NSString).lastPathComponent } ?? "Built-in (no BIOS file)"
        biosLabel.toolTip = Settings.biosPath
        bootLogo.state = Settings.showBootLogo ? .on : .off
        bootLogo.isEnabled = Settings.biosPath != nil
        volume.floatValue = Settings.volume
        speed.selectItem(withTag: Settings.fastForwardSpeed)
    }

    // MARK: Key capture

    @objc private func captureKey(_ sender: NSButton) {
        cancelPadCapture()
        capturing = InputAction.allCases[sender.tag]
        refresh()
        installMonitor()
    }

    private func installMonitor() {
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self else { return event }
                if self.capturingPad != nil {
                    // Esc cancels a controller capture; other keys behave as usual.
                    guard event.type == .keyDown, event.keyCode == 53 else { return event }
                    self.cancelPadCapture()
                    return nil
                }
                guard let action = self.capturing else { return event }
                if event.type == .flagsChanged && !KeyNames.modifierKeys.contains(event.keyCode) { return event }
                if event.type == .keyDown && event.keyCode != 53 { // Esc cancels
                    Settings.setKey(event.keyCode, for: action)
                } else if event.type == .flagsChanged {
                    Settings.setKey(event.keyCode, for: action)
                }
                self.capturing = nil
                self.stopMonitor()
                self.refresh()
                self.onChange?()
                return nil
            }
        }
    }

    private func stopMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    @objc private func restoreKeys() {
        Settings.resetKeys()
        capturing = nil
        stopMonitor()
        refresh()
        onChange?()
    }

    // MARK: Controller capture

    @objc private func capturePad(_ sender: NSButton) {
        let action = InputAction.allCases[sender.tag]
        if capturingPad == action { return cancelPadCapture() } // a second click cancels
        cancelPadCapture()
        capturing = nil
        capturingPad = action
        installMonitor()
        refresh()
        input.beginCapture { [weak self] pad in
            guard let self else { return }
            Settings.bindPadInput(pad, to: action)
            self.capturingPad = nil
            self.stopMonitor()
            self.refresh()
            self.onChange?()
        }
    }

    private func cancelPadCapture() {
        guard capturingPad != nil else { return }
        capturingPad = nil
        input.cancelCapture()
        stopMonitor()
        refresh()
    }

    @objc private func restorePadInputs() {
        cancelPadCapture()
        Settings.resetPadInputs()
        refresh()
        onChange?()
    }

    @objc private func toggleLeftStick() {
        Settings.leftStickMoves = leftStick.state == .on
        onChange?()
    }

    func windowWillClose(_ notification: Notification) {
        cancelPadCapture()
        capturing = nil
        stopMonitor()
        refresh()
    }

    // MARK: BIOS

    @objc private func chooseBIOS() {
        let panel = NSOpenPanel()
        panel.message = "Choose a 16 KB GBA BIOS dump"
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try BIOSImage.load(url: url)
            Settings.biosPath = url.path
            if !BIOSImage.isRetail(data) {
                let alert = NSAlert()
                alert.messageText = "This BIOS is not the standard GBA retail BIOS."
                alert.informativeText = "It will be used, but some games may not run correctly."
                alert.runModal()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
        refresh()
        onChange?()
    }

    @objc private func clearBIOS() {
        Settings.biosPath = nil
        refresh()
        onChange?()
    }

    @objc private func toggleBootLogo() {
        Settings.showBootLogo = bootLogo.state == .on
        onChange?()
    }

    // MARK: Emulation

    @objc private func volumeChanged() {
        Settings.volume = volume.floatValue
        onChange?()
    }

    @objc private func speedChanged() {
        Settings.fastForwardSpeed = speed.selectedTag()
        onChange?()
    }
}
