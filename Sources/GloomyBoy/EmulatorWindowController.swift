import GloomyBoyCore
import AppKit

/// The main window: the game view plus a placeholder and transient status messages.
final class EmulatorWindowController: NSWindowController, NSWindowDelegate {
    let gameView: GameView
    private let input: InputController
    private let placeholder: NSTextField
    private let toast: NSTextField
    private var toastTimer: Timer?
    /// The size of the picture: 240x160 for the Game Boy Advance, 160x144 for the others.
    private var screen = (width: 240, height: 160)

    init(input: InputController) {
        self.input = input
        let scale = CGFloat(max(1, min(6, Settings.windowScale)))
        let rect = NSRect(x: 0, y: 0, width: 240 * scale, height: 160 * scale)
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "GloomyBoy"
        window.contentAspectRatio = NSSize(width: 3, height: 2)
        window.contentMinSize = NSSize(width: 240, height: 160)
        window.collectionBehavior = [.fullScreenPrimary]
        window.backgroundColor = .black
        window.setFrameAutosaveName("MainWindow")

        let container = NSView(frame: rect)
        gameView = GameView(frame: rect)
        gameView.autoresizingMask = [.width, .height]
        gameView.input = input
        container.addSubview(gameView)

        placeholder = NSTextField(labelWithString: "Open a Game Boy, Game Boy Color or Game Boy Advance ROM (⌘O)\nor drop a .gba, .gbc or .gb file here")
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
        if let session, (session.frames.width, session.frames.height) != screen {
            screen = (session.frames.width, session.frames.height)
            fitWindowToScreen()
        }
        gameView.session = session
        placeholder.isHidden = session != nil
        window?.title = session?.displayTitle ?? "GloomyBoy"
        window?.representedURL = session?.romURL
        window?.makeFirstResponder(gameView)
    }

    /// Keeps the window's scale but gives it the new game's proportions.
    private func fitWindowToScreen() {
        guard let window else { return }
        window.contentAspectRatio = NSSize(width: screen.width, height: screen.height)
        window.contentMinSize = NSSize(width: screen.width, height: screen.height)
        guard !window.styleMask.contains(.fullScreen) else { return }
        let scale = CGFloat(max(1, min(6, Settings.windowScale)))
        let size = NSSize(width: CGFloat(screen.width) * scale, height: CGFloat(screen.height) * scale)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    func setScale(_ n: Int) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        Settings.windowScale = n
        let size = NSSize(width: screen.width * n, height: screen.height * n)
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
