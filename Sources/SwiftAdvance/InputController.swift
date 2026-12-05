import AdvanceCore
import AppKit
import GameController

/// Merges keyboard and game controller state into GBA buttons and the fast-forward hold.
final class InputController {
    /// Called whenever the combined state changes.
    var onChange: ((GBAButtons, Bool) -> Void)?

    private var keysDown = Set<UInt16>()
    private var bindings: [UInt16: InputAction] = [:]
    private var padButtons: GBAButtons = []
    private var padFastForward = false

    init() {
        reloadBindings()
        let nc = NotificationCenter.default
        nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.attach(c) }
        }
        nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            self?.padButtons = []
            self?.padFastForward = false
            self?.notify()
        }
        GCController.controllers().forEach(attach)
    }

    func reloadBindings() {
        bindings = [:]
        for action in InputAction.allCases { bindings[Settings.key(for: action)] = action }
    }

    // MARK: Keyboard

    /// Returns true if the key is bound (and so consumed).
    @discardableResult
    func key(_ code: UInt16, down: Bool) -> Bool {
        guard bindings[code] != nil else { return false }
        if down { keysDown.insert(code) } else { keysDown.remove(code) }
        notify()
        return true
    }

    func releaseAll() {
        keysDown.removeAll()
        notify()
    }

    // MARK: Game controllers

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        pad.valueChangedHandler = { [weak self] gamepad, _ in self?.read(gamepad) }
    }

    private func read(_ g: GCExtendedGamepad) {
        var b: GBAButtons = []
        // Positional mapping: the right face button is A, the bottom one is B.
        if g.buttonB.isPressed || g.buttonY.isPressed { b.insert(.a) }
        if g.buttonA.isPressed || g.buttonX.isPressed { b.insert(.b) }
        if g.leftShoulder.isPressed { b.insert(.l) }
        if g.rightShoulder.isPressed { b.insert(.r) }
        if g.buttonMenu.isPressed { b.insert(.start) }
        if g.buttonOptions?.isPressed == true { b.insert(.select) }
        let x = g.leftThumbstick.xAxis.value, y = g.leftThumbstick.yAxis.value
        if g.dpad.left.isPressed || x < -0.5 { b.insert(.left) }
        if g.dpad.right.isPressed || x > 0.5 { b.insert(.right) }
        if g.dpad.up.isPressed || y > 0.5 { b.insert(.up) }
        if g.dpad.down.isPressed || y < -0.5 { b.insert(.down) }
        padButtons = b
        padFastForward = g.rightTrigger.value > 0.5
        notify()
    }

    // MARK: State

    private func notify() {
        var buttons = padButtons
        var ff = padFastForward
        for code in keysDown {
            guard let action = bindings[code] else { continue }
            if let b = action.button { buttons.insert(b) } else { ff = true }
        }
        onChange?(buttons, ff)
    }
}
