import AdvanceCore
import AppKit

/// Settings: key bindings, BIOS, audio and fast-forward.
final class PreferencesWindowController: NSWindowController {
    var onChange: (() -> Void)?

    private var keyButtons: [InputAction: NSButton] = [:]
    private var capturing: InputAction?
    private var monitor: Any?
    private let biosLabel = NSTextField(labelWithString: "")
    private let bootLogo = NSButton(checkboxWithTitle: "Show the BIOS intro", target: nil, action: nil)
    private let volume = NSSlider(value: 0.8, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let speed = NSPopUpButton()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        super.init(window: window)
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

    private func buildContent() {
        var rows: [[NSView]] = []
        var headers: [Int] = []
        func header(_ title: String) {
            headers.append(rows.count)
            rows.append([section(title), NSGridCell.emptyContentView])
        }

        header("Controls")
        for action in InputAction.allCases {
            let button = NSButton(title: "", target: self, action: #selector(captureKey(_:)))
            button.bezelStyle = .rounded
            button.tag = InputAction.allCases.firstIndex(of: action)!
            button.widthAnchor.constraint(equalToConstant: 160).isActive = true
            keyButtons[action] = button
            rows.append([NSTextField(labelWithString: action.title + ":"), button])
        }
        let resetKeys = NSButton(title: "Restore Default Keys", target: self, action: #selector(restoreKeys))
        rows.append([NSGridCell.emptyContentView, resetKeys])
        let padNote = NSTextField(labelWithString: "Game controllers map automatically; hold the right trigger to fast-forward.")
        padNote.font = .systemFont(ofSize: 11)
        padNote.textColor = .secondaryLabelColor
        rows.append([NSGridCell.emptyContentView, padNote])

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
        let biosNote = NSTextField(labelWithString: "BIOS changes apply the next time a game is opened.")
        biosNote.font = .systemFont(ofSize: 11)
        biosNote.textColor = .secondaryLabelColor
        rows.append([NSGridCell.emptyContentView, biosNote])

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

        let grid = NSGridView(views: rows)
        grid.rowSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        for i in headers {
            grid.row(at: i).topPadding = i == 0 ? 0 : 10
            grid.cell(atColumnIndex: 0, rowIndex: i).xPlacement = .leading
            grid.mergeCells(inHorizontalRange: NSRange(location: 0, length: 2), verticalRange: NSRange(location: i, length: 1))
        }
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
        biosLabel.stringValue = Settings.biosPath.map { ($0 as NSString).lastPathComponent } ?? "Built-in (no BIOS file)"
        biosLabel.toolTip = Settings.biosPath
        bootLogo.state = Settings.showBootLogo ? .on : .off
        bootLogo.isEnabled = Settings.biosPath != nil
        volume.floatValue = Settings.volume
        speed.selectItem(withTag: Settings.fastForwardSpeed)
    }

    // MARK: Key capture

    @objc private func captureKey(_ sender: NSButton) {
        capturing = InputAction.allCases[sender.tag]
        refresh()
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self, let action = self.capturing else { return event }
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
