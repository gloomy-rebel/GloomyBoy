import AdvanceCore
import Foundation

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
