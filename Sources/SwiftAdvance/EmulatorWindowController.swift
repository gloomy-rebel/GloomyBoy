import AdvanceCore
import AppKit

/// The main window: the game view plus a placeholder and transient status messages.
final class EmulatorWindowController: NSWindowController, NSWindowDelegate {
    let gameView: GameView
    private let input: InputController
    private let placeholder: NSTextField
    private let toast: NSTextField
    private var toastTimer: Timer?

    init(input: InputController) {
        self.input = input
        let scale = CGFloat(max(1, min(6, Settings.windowScale)))
        let rect = NSRect(x: 0, y: 0, width: CGFloat(PPU.width) * scale, height: CGFloat(PPU.height) * scale)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "SwiftAdvance"
        window.contentAspectRatio = NSSize(width: 3, height: 2)
        window.contentMinSize = NSSize(width: PPU.width, height: PPU.height)
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = .black
        window.setFrameAutosaveName("MainWindow")

        let container = NSView(frame: rect)
        gameView = GameView(frame: rect)
        gameView.autoresizingMask = [.width, .height]
        gameView.input = input
        container.addSubview(gameView)

        placeholder = NSTextField(labelWithString: "Open a Game Boy Advance ROM (⌘O)\nor drop a .gba file here")
        placeholder.alignment = .center
        placeholder.textColor = .secondaryLabelColor
        placeholder.font = .systemFont(ofSize: 15, weight: .medium)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(placeholder)

        toast = NSTextField(labelWithString: "")
        toast.font = .systemFont(ofSize: 13, weight: .semibold)
        toast.textColor = .white
        toast.drawsBackground = true
        toast.backgroundColor = NSColor.black.withAlphaComponent(0.65)
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 6
        toast.isHidden = true
        toast.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(toast)

        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            toast.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            toast.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])

        window.contentView = container
        super.init(window: window)
        window.delegate = self
        window.center()
        window.makeFirstResponder(gameView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(session: EmulatorSession?) {
        gameView.session = session
        placeholder.isHidden = session != nil
        window?.title = session?.displayTitle ?? "SwiftAdvance"
        window?.representedURL = session?.romURL
        window?.makeFirstResponder(gameView)
    }

    func setScale(_ n: Int) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        Settings.windowScale = n
        let size = NSSize(width: PPU.width * n, height: PPU.height * n)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true, animate: true)
    }

    func showMessage(_ text: String) {
        toast.stringValue = "  \(text)  "
        toast.isHidden = false
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            self?.toast.isHidden = true
        }
    }

    func windowDidResignKey(_ notification: Notification) { input.releaseAll() }

    /// Called when the user closes the game window.
    var onClose: (() -> Void)?

    func windowWillClose(_ notification: Notification) { onClose?() }
}
