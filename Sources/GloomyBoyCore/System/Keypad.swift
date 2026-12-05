/// GBA buttons as KEYINPUT bit masks.
public struct GBAButtons: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let a      = GBAButtons(rawValue: 1 << 0)
    public static let b      = GBAButtons(rawValue: 1 << 1)
    public static let select = GBAButtons(rawValue: 1 << 2)
    public static let start  = GBAButtons(rawValue: 1 << 3)
    public static let right  = GBAButtons(rawValue: 1 << 4)
    public static let left   = GBAButtons(rawValue: 1 << 5)
    public static let up     = GBAButtons(rawValue: 1 << 6)
    public static let down   = GBAButtons(rawValue: 1 << 7)
    public static let r      = GBAButtons(rawValue: 1 << 8)
    public static let l      = GBAButtons(rawValue: 1 << 9)

    public static let all: [(name: String, button: GBAButtons)] = [
        ("A", .a), ("B", .b), ("Select", .select), ("Start", .start),
        ("Right", .right), ("Left", .left), ("Up", .up), ("Down", .down),
        ("R", .r), ("L", .l),
    ]
}

/// KEYINPUT / KEYCNT.
final class Keypad {
    unowned(unsafe) let irq: InterruptController
    private(set) var pressed: GBAButtons = []
    var keycnt: UInt16 = 0 { didSet { checkIRQ() } }

    init(irq: InterruptController) { self.irq = irq }

    /// KEYINPUT is active-low.
    var keyinput: UInt16 { ~pressed.rawValue & 0x03FF }

    func set(_ buttons: GBAButtons) {
        var b = buttons
        // A real D-pad cannot press opposite directions; some games break if it happens.
        if b.contains([.left, .right]) { b.remove([.left, .right]) }
        if b.contains([.up, .down]) { b.remove([.up, .down]) }
        guard b != pressed else { return }
        pressed = b
        checkIRQ()
    }

    private func checkIRQ() {
        guard keycnt & 0x4000 != 0 else { return }
        let mask = keycnt & 0x03FF
        let hit = pressed.rawValue & mask
        let fire = keycnt & 0x8000 != 0 ? (hit == mask && mask != 0) : hit != 0
        if fire { irq.request(.keypad) }
    }

    func save(_ w: StateWriter) { w.write(pressed.rawValue); w.write(keycnt) }
    func load(_ r: StateReader) throws {
        pressed = GBAButtons(rawValue: try r.read())
        keycnt = try r.read()
    }
}
