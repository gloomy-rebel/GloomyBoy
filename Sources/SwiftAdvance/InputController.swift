import AdvanceCore
import AppKit
import GameController

/// Merges keyboard and game controller state into GBA buttons and the fast-forward hold.
final class InputController {
    /// Called whenever the combined state changes.
    var onChange: ((GBAButtons, Bool) -> Void)?
    /// Called when a controller connects or disconnects.
    var onControllersChanged: (() -> Void)?

    /// Connected controllers that have a full set of gamepad controls.
    private(set) var controllers: [GCController] = []

    private var keysDown = Set<UInt16>()
    private var bindings: [UInt16: InputAction] = [:]
    private var padBindings: [(action: InputAction, input: PadInput)] = []
    private var leftStickMoves = true
    private var padStates: [ObjectIdentifier: (buttons: GBAButtons, fastForward: Bool)] = [:]

    private var capture: ((PadInput) -> Void)?
    private var heldAtCaptureStart = Set<PadInput>()

    init() {
        reloadBindings()
        let nc = NotificationCenter.default
        nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.attach(c) }
        }
        nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] n in
            if let c = n.object as? GCController { self?.detach(c) }
        }
        GCController.controllers().forEach(attach)
    }

    func reloadBindings() {
        bindings = [:]
        for action in InputAction.allCases { bindings[Settings.key(for: action)] = action }
        padBindings = InputAction.allCases.compactMap { action in Settings.padInput(for: action).map { (action, $0) } }
        leftStickMoves = Settings.leftStickMoves
        if capture == nil { controllers.forEach(read) }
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
        guard controller.extendedGamepad != nil, !controllers.contains(where: { $0 === controller }) else { return }
        controllers.append(controller)
        controller.physicalInputProfile.valueDidChangeHandler = { [weak self, weak controller] _, _ in
            guard let self, let controller else { return }
            self.controllerChanged(controller)
        }
        onControllersChanged?()
    }

    private func detach(_ controller: GCController) {
        controllers.removeAll { $0 === controller }
        padStates[ObjectIdentifier(controller)] = nil
        notify()
        onControllersChanged?()
    }

    private func controllerChanged(_ controller: GCController) {
        guard let done = capture else { return read(controller) }
        let held = Self.activeInputs(controller.physicalInputProfile)
        // An input held when capture began counts only after it is released and pressed again.
        heldAtCaptureStart.formIntersection(held)
        if let input = held.first(where: { !heldAtCaptureStart.contains($0) }) {
            capture = nil
            done(input)
        }
    }

    private func read(_ controller: GCController) {
        let profile = controller.physicalInputProfile
        var buttons: GBAButtons = []
        var fastForward = false
        for (action, input) in padBindings where (Self.element(input, in: profile)?.value ?? 0) > 0.5 {
            if let b = action.button { buttons.insert(b) } else { fastForward = true }
        }
        if leftStickMoves, let stick = profile.dpads[GCInputLeftThumbstick] {
            if stick.left.value > 0.5 { buttons.insert(.left) }
            if stick.right.value > 0.5 { buttons.insert(.right) }
            if stick.up.value > 0.5 { buttons.insert(.up) }
            if stick.down.value > 0.5 { buttons.insert(.down) }
        }
        padStates[ObjectIdentifier(controller)] = (buttons, fastForward)
        notify()
    }

    private static func element(_ input: PadInput, in profile: GCPhysicalInputProfile) -> GCControllerButtonInput? {
        guard let direction = input.direction else { return profile.buttons[input.element] }
        return profile.dpads[input.element]?.button(direction)
    }

    /// Inputs pressed past halfway, D-pad and stick directions first. The Home button is
    /// left out: macOS keeps it for itself.
    private static func activeInputs(_ profile: GCPhysicalInputProfile) -> [PadInput] {
        var result: [PadInput] = []
        var directionButtons = Set<ObjectIdentifier>()
        for (name, pad) in profile.dpads.sorted(by: { $0.key < $1.key }) {
            for direction in PadInput.Direction.allCases {
                let button = pad.button(direction)
                directionButtons.insert(ObjectIdentifier(button))
                if button.value > 0.5 { result.append(PadInput(name, direction)) }
            }
        }
        // One button can be listed under several names; keep the first standard one.
        var seen = Set<ObjectIdentifier>()
        let names = profile.buttons.keys.sorted { a, b in
            let (sa, sb) = (PadInput(a).fallbackName != a, PadInput(b).fallbackName != b)
            return sa != sb ? sa : a < b
        }
        for name in names where name != GCInputButtonHome {
            guard let button = profile.buttons[name] else { continue }
            let id = ObjectIdentifier(button)
            guard !directionButtons.contains(id), seen.insert(id).inserted else { continue }
            if button.value > 0.5 { result.append(PadInput(name)) }
        }
        return result
    }

    // MARK: Binding

    /// Waits for the next controller input and passes it to `done`. Controllers don't reach
    /// the game meanwhile.
    func beginCapture(_ done: @escaping (PadInput) -> Void) {
        heldAtCaptureStart = Set(controllers.flatMap { Self.activeInputs($0.physicalInputProfile) })
        capture = done
        padStates.removeAll()
        notify()
    }

    func cancelCapture() {
        guard capture != nil else { return }
        capture = nil
        controllers.forEach(read)
    }

    /// A display name and SF Symbol for `input`, named by a connected controller when possible.
    func describe(_ input: PadInput) -> (title: String, symbol: String?) {
        let profile = controllers.first?.physicalInputProfile
        guard let direction = input.direction else {
            let button = profile?.buttons[input.element]
            return (button?.localizedName ?? input.fallbackName, button?.sfSymbolsName)
        }
        guard let pad = profile?.dpads[input.element], let name = pad.localizedName else {
            return (input.fallbackName, nil)
        }
        return ("\(name) \(direction.title)", pad.button(direction).sfSymbolsName)
    }

    // MARK: State

    private func notify() {
        var buttons: GBAButtons = []
        var ff = false
        for state in padStates.values {
            buttons.formUnion(state.buttons)
            ff = ff || state.fastForward
        }
        for code in keysDown {
            guard let action = bindings[code] else { continue }
            if let b = action.button { buttons.insert(b) } else { ff = true }
        }
        onChange?(buttons, ff)
    }
}

private extension GCControllerDirectionPad {
    func button(_ direction: PadInput.Direction) -> GCControllerButtonInput {
        switch direction {
        case .up: return up
        case .down: return down
        case .left: return left
        case .right: return right
        }
    }
}
