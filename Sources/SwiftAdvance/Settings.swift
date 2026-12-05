import AdvanceCore
import Foundation
import GameController

/// One game-controller input: a button or trigger, or one direction of a D-pad or stick.
/// `element` is the GameController element name, such as "Button A" or "Direction Pad".
struct PadInput: Hashable {
    enum Direction: String, CaseIterable {
        case up, down, left, right
        var title: String { rawValue.capitalized }
    }

    var element: String
    var direction: Direction?

    init(_ element: String, _ direction: Direction? = nil) {
        self.element = element
        self.direction = direction
    }

    /// Parses the stored form, "Button A" or "Direction Pad/left".
    init?(storage: String) {
        guard !storage.isEmpty else { return nil }
        let parts = storage.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            guard let direction = Direction(rawValue: parts[1]) else { return nil }
            self.init(parts[0], direction)
        } else {
            self.init(storage)
        }
    }

    var storage: String { direction.map { "\(element)/\($0.rawValue)" } ?? element }

    /// A name to show when no connected controller can name the element itself.
    var fallbackName: String {
        let names: [String: String] = [
            GCInputButtonA: "A", GCInputButtonB: "B", GCInputButtonX: "X", GCInputButtonY: "Y",
            GCInputLeftShoulder: "Left Shoulder", GCInputRightShoulder: "Right Shoulder",
            GCInputLeftTrigger: "Left Trigger", GCInputRightTrigger: "Right Trigger",
            GCInputButtonMenu: "Menu", GCInputButtonOptions: "Options", GCInputButtonShare: "Share",
            GCInputDirectionPad: "D-pad", GCInputLeftThumbstick: "Left Stick", GCInputRightThumbstick: "Right Stick",
            GCInputLeftThumbstickButton: "Left Stick Button", GCInputRightThumbstickButton: "Right Stick Button",
        ]
        let base = names[element] ?? element
        return direction.map { "\(base) \($0.title)" } ?? base
    }
}

/// Actions that can be bound to keys.
enum InputAction: String, CaseIterable {
    case a, b, select, start, right, left, up, down, r, l, fastForward

    var title: String {
        switch self {
        case .a: return "A"
        case .b: return "B"
        case .select: return "Select"
        case .start: return "Start"
        case .right: return "Right"
        case .left: return "Left"
        case .up: return "Up"
        case .down: return "Down"
        case .r: return "R"
        case .l: return "L"
        case .fastForward: return "Fast-Forward (hold)"
        }
    }

    var button: GBAButtons? {
        switch self {
        case .a: return .a
        case .b: return .b
        case .select: return .select
        case .start: return .start
        case .right: return .right
        case .left: return .left
        case .up: return .up
        case .down: return .down
        case .r: return .r
        case .l: return .l
        case .fastForward: return nil
        }
    }

    /// Default key codes (ANSI layout).
    var defaultKey: UInt16 {
        switch self {
        case .a: return 7          // X
        case .b: return 6          // Z
        case .select: return 51    // Delete
        case .start: return 36     // Return
        case .right: return 124
        case .left: return 123
        case .up: return 126
        case .down: return 125
        case .r: return 1          // S
        case .l: return 0          // A
        case .fastForward: return 48 // Tab
        }
    }

    /// Default controller inputs, by position: the right face button is A, the bottom one is B.
    var defaultPadInput: PadInput {
        switch self {
        case .a: return PadInput(GCInputButtonB)
        case .b: return PadInput(GCInputButtonA)
        case .select: return PadInput(GCInputButtonOptions)
        case .start: return PadInput(GCInputButtonMenu)
        case .right: return PadInput(GCInputDirectionPad, .right)
        case .left: return PadInput(GCInputDirectionPad, .left)
        case .up: return PadInput(GCInputDirectionPad, .up)
        case .down: return PadInput(GCInputDirectionPad, .down)
        case .r: return PadInput(GCInputRightShoulder)
        case .l: return PadInput(GCInputLeftShoulder)
        case .fastForward: return PadInput(GCInputRightTrigger)
        }
    }
}

/// User preferences stored in UserDefaults.
enum Settings {
    private static let defaults = UserDefaults.standard

    static func key(for action: InputAction) -> UInt16 {
        if let v = defaults.object(forKey: "key.\(action.rawValue)") as? Int { return UInt16(v) }
        return action.defaultKey
    }

    static func setKey(_ code: UInt16, for action: InputAction) {
        defaults.set(Int(code), forKey: "key.\(action.rawValue)")
    }

    static func resetKeys() {
        for a in InputAction.allCases { defaults.removeObject(forKey: "key.\(a.rawValue)") }
    }

    /// The controller input bound to `action`, or nil when it has none.
    static func padInput(for action: InputAction) -> PadInput? {
        guard let stored = defaults.string(forKey: "pad.\(action.rawValue)") else { return action.defaultPadInput }
        return PadInput(storage: stored)
    }

    /// Binds `input` to `action`, taking it from any other action that had it.
    static func bindPadInput(_ input: PadInput, to action: InputAction) {
        for other in InputAction.allCases where other != action && padInput(for: other) == input {
            defaults.set("", forKey: "pad.\(other.rawValue)")
        }
        defaults.set(input.storage, forKey: "pad.\(action.rawValue)")
    }

    static func resetPadInputs() {
        for a in InputAction.allCases { defaults.removeObject(forKey: "pad.\(a.rawValue)") }
    }

    /// Whether the left stick moves like the D-pad, whatever the directions are bound to.
    static var leftStickMoves: Bool {
        get { defaults.object(forKey: "leftStickMoves") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "leftStickMoves") }
    }

    static var biosPath: String? {
        get { defaults.string(forKey: "biosPath") }
        set { defaults.set(newValue, forKey: "biosPath") }
    }

    static var showBootLogo: Bool {
        get { defaults.bool(forKey: "showBootLogo") }
        set { defaults.set(newValue, forKey: "showBootLogo") }
    }

    static var volume: Float {
        get { defaults.object(forKey: "volume") as? Float ?? 0.8 }
        set { defaults.set(newValue, forKey: "volume") }
    }

    static var smoothing: Bool {
        get { defaults.bool(forKey: "smoothing") }
        set { defaults.set(newValue, forKey: "smoothing") }
    }

    static var integerScaling: Bool {
        get { defaults.bool(forKey: "integerScaling") }
        set { defaults.set(newValue, forKey: "integerScaling") }
    }

    /// Fast-forward speed multiplier; 0 means unlimited.
    static var fastForwardSpeed: Int {
        get { defaults.object(forKey: "fastForwardSpeed") as? Int ?? 4 }
        set { defaults.set(newValue, forKey: "fastForwardSpeed") }
    }

    static var windowScale: Int {
        get { defaults.object(forKey: "windowScale") as? Int ?? 3 }
        set { defaults.set(newValue, forKey: "windowScale") }
    }

    static var recentROMs: [String] {
        get { defaults.stringArray(forKey: "recentROMs") ?? [] }
        set { defaults.set(Array(newValue.prefix(10)), forKey: "recentROMs") }
    }

    static func noteRecent(_ url: URL) {
        var list = recentROMs.filter { $0 != url.path }
        list.insert(url.path, at: 0)
        recentROMs = list
    }

    /// ~/Library/Application Support/SwiftAdvance/<name>, created on demand.
    static func supportDirectory(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SwiftAdvance").appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
