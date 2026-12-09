import GloomyBoyCore

/// The video unit: runs the 154-line, 456-dot frame, raises the STAT and VBlank interrupts and
/// draws each visible line when the pixel transfer starts. Handles the original Game Boy's four
/// shades and the Color model's palettes, second VRAM bank and tile attributes.
final class GBPPU {
    static let width = 160
    static let height = 144
    static let dotsPerLine = 456
    static let linesPerFrame = 154
    static let dotsPerFrame = dotsPerLine * linesPerFrame

    /// Shades of the original screen, lightest first, as BGRA.
    static let shades: [UInt32] = [0xFFE0_F8D0, 0xFF88_C070, 0xFF34_6856, 0xFF08_1820]

    unowned(unsafe) let bus: GBBus
    let framebuffer = UnsafeMutablePointer<UInt32>.allocate(capacity: GBPPU.width * GBPPU.height)
    private let bgIndex = UnsafeMutablePointer<UInt8>.allocate(capacity: GBPPU.width)
    private let bgPriority = UnsafeMutablePointer<Bool>.allocate(capacity: GBPPU.width)
    private let spriteDrawn = UnsafeMutablePointer<Bool>.allocate(capacity: GBPPU.width)

    // Registers
    var lcdc: UInt8 = 0x91
    private var statEnables: UInt8 = 0
    private var scy: UInt8 = 0, scx: UInt8 = 0
    private(set) var ly: UInt8 = 0
    private var lyc: UInt8 = 0
    var dma: UInt8 = 0
    private var bgp: UInt8 = 0xFC, obp0: UInt8 = 0xFF, obp1: UInt8 = 0xFF
    private var wy: UInt8 = 0, wx: UInt8 = 0
    // Color palette memory: 8 palettes of 4 little-endian RGB555 colors each.
    private var bcps: UInt8 = 0, ocps: UInt8 = 0
    private var opri: UInt8 = 0
    private var bgPalette = [UInt8](repeating: 0xFF, count: 64)
    private var objPalette = [UInt8](repeating: 0xFF, count: 64)

    // Timing
    private(set) var mode = 2
    private var dot = 0
    private var transferLength = 172
    private var windowLine = 0
    private var statLine = false
    private var offDots = 0
    /// Set when a frame has been completed (at the start of VBlank).
    var frameReady = false

    private var lcdOn: Bool { lcdc & 0x80 != 0 }
    var vramBlocked: Bool { lcdOn && mode == 3 }
    var oamBlocked: Bool { lcdOn && (mode == 2 || mode == 3) }
    var inHBlank: Bool { lcdOn && mode == 0 }

    init(bus: GBBus) {
        self.bus = bus
        reset()
    }

    deinit { framebuffer.deallocate(); bgIndex.deallocate(); bgPriority.deallocate(); spriteDrawn.deallocate() }

    func reset() {
        lcdc = 0x91; statEnables = 0; scy = 0; scx = 0; ly = 0; lyc = 0; dma = 0
        bgp = 0xFC; obp0 = 0xFF; obp1 = 0xFF; wy = 0; wx = 0
        bcps = 0; ocps = 0; opri = 0
        bgPalette = [UInt8](repeating: 0xFF, count: 64)
        objPalette = [UInt8](repeating: 0xFF, count: 64)
        mode = 2; dot = 0; windowLine = 0; statLine = false; offDots = 0; frameReady = false
        framebuffer.initialize(repeating: GBPPU.shades[0], count: GBPPU.width * GBPPU.height)
        // Frame data starts at the top; the boot ROM leaves the LCD on.
        transferLength = 172
    }

    // MARK: - Registers

    func read(_ address: UInt16) -> UInt8 {
        switch address {
        case 0xFF40: return lcdc
        case 0xFF41:
            let coincidence: UInt8 = ly == lyc ? 4 : 0
            return 0x80 | statEnables | coincidence | (lcdOn ? UInt8(mode) : 0)
        case 0xFF42: return scy
        case 0xFF43: return scx
        case 0xFF44: return lcdOn ? ly : 0
        case 0xFF45: return lyc
        case 0xFF46: return dma
        case 0xFF47: return bgp
        case 0xFF48: return obp0
        case 0xFF49: return obp1
        case 0xFF4A: return wy
        case 0xFF4B: return wx
        case 0xFF68: return bcps | 0x40
        case 0xFF69: return bgPalette[Int(bcps & 0x3F)]
        case 0xFF6A: return ocps | 0x40
        case 0xFF6B: return objPalette[Int(ocps & 0x3F)]
        case 0xFF6C: return opri | 0xFE
        default: return 0xFF
        }
    }

    func write(_ address: UInt16, _ value: UInt8) {
        switch address {
        case 0xFF40: setLCDC(value)
        case 0xFF41: statEnables = value & 0x78; updateStat()
        case 0xFF42: scy = value
        case 0xFF43: scx = value
        case 0xFF45: lyc = value; updateStat()
        case 0xFF47: bgp = value
        case 0xFF48: obp0 = value
        case 0xFF49: obp1 = value
        case 0xFF4A: wy = value
        case 0xFF4B: wx = value
        case 0xFF68: bcps = value & 0xBF
        case 0xFF69:
            bgPalette[Int(bcps & 0x3F)] = value
            if bcps & 0x80 != 0 { bcps = (bcps & 0x80) | ((bcps &+ 1) & 0x3F) }
        case 0xFF6A: ocps = value & 0xBF
        case 0xFF6B:
            objPalette[Int(ocps & 0x3F)] = value
            if ocps & 0x80 != 0 { ocps = (ocps & 0x80) | ((ocps &+ 1) & 0x3F) }
        case 0xFF6C: opri = value & 1
        default: break
        }
    }

    private func setLCDC(_ value: UInt8) {
        let wasOn = lcdOn
        lcdc = value
        if wasOn && !lcdOn {
            // Turning the LCD off resets the line counter and blanks the screen.
            ly = 0; dot = 0; mode = 0; windowLine = 0; statLine = false; offDots = 0
            framebuffer.initialize(repeating: GBPPU.shades[0], count: GBPPU.width * GBPPU.height)
        } else if !wasOn && lcdOn {
            ly = 0; dot = 0; mode = 2; windowLine = 0; offDots = 0
            updateStat()
        }
    }

    // MARK: - Timing

    func advance(_ dots: Int) {
        guard lcdOn else {
            offDots += dots
            if offDots >= GBPPU.dotsPerFrame { offDots -= GBPPU.dotsPerFrame; frameReady = true }
            return
        }
        var left = dots
        while left > 0 {
            let limit = nextBoundary()
            let step = min(left, limit - dot)
            dot += step
            left -= step
            if dot == limit { reachBoundary() }
        }
    }

    private func nextBoundary() -> Int {
        if ly >= 144 { return GBPPU.dotsPerLine }
        if dot < 80 { return 80 }
        if dot < 80 + transferLength { return 80 + transferLength }
        return GBPPU.dotsPerLine
    }

    private func reachBoundary() {
        if dot == GBPPU.dotsPerLine {
            dot = 0
            ly += 1
            if ly == 144 {
                mode = 1
                bus.request(0x01)
                frameReady = true
            } else if ly == UInt8(GBPPU.linesPerFrame) {
                ly = 0
                windowLine = 0
                mode = 2
            } else if ly < 144 {
                mode = 2
            }
            updateStat()
        } else if mode == 2 {
            mode = 3
            renderLine()
            updateStat()
        } else if mode == 3 {
            mode = 0
            bus.hdmaHBlank()
            updateStat()
        }
    }

    /// The STAT interrupt line is the OR of every enabled source; it fires on a rising edge.
    private func updateStat() {
        guard lcdOn else { statLine = false; return }
        let line = (mode == 0 && statEnables & 0x08 != 0) || (mode == 1 && statEnables & 0x10 != 0)
            || (mode == 2 && statEnables & 0x20 != 0) || (ly == lyc && statEnables & 0x40 != 0)
        if line && !statLine { bus.request(0x02) }
        statLine = line
    }

    // MARK: - Drawing

    private func color555(_ palette: [UInt8], _ index: Int) -> UInt32 {
        let value = UInt16(palette[index * 2]) | UInt16(palette[index * 2 + 1]) << 8
        let r = UInt32(value & 0x1F), g = UInt32(value >> 5 & 0x1F), b = UInt32(value >> 10 & 0x1F)
        return 0xFF00_0000 | (r << 3 | r >> 2) << 16 | (g << 3 | g >> 2) << 8 | (b << 3 | b >> 2)
    }

    private func renderLine() {
        let y = Int(ly)
        guard y < GBPPU.height else { return }
        let out = framebuffer + y * GBPPU.width
        let color = bus.isColor
        let vram = bus.vram

        // Background and window
        let bgOn = lcdc & 1 != 0
        var windowUsed = false
        if !color && !bgOn {
            let blank = GBPPU.shades[Int(bgp & 3)]
            for x in 0..<GBPPU.width { out[x] = blank; bgIndex[x] = 0; bgPriority[x] = false }
        } else {
            let bgMap = lcdc & 0x08 != 0 ? 0x1C00 : 0x1800
            let winMap = lcdc & 0x40 != 0 ? 0x1C00 : 0x1800
            let unsignedTiles = lcdc & 0x10 != 0
            let windowOn = lcdc & 0x20 != 0 && y >= Int(wy) && Int(wx) <= 166
            for x in 0..<GBPPU.width {
                let px: Int, py: Int, map: Int
                if windowOn && x + 7 >= Int(wx) {
                    px = x + 7 - Int(wx); py = windowLine; map = winMap
                    windowUsed = true
                } else {
                    px = (x + Int(scx)) & 0xFF; py = (y + Int(scy)) & 0xFF; map = bgMap
                }
                let mapOffset = map + (py >> 3) * 32 + (px >> 3)
                let tile = Int(vram[mapOffset])
                let attr = color ? Int(vram[0x2000 + mapOffset]) : 0
                var row = py & 7
                if attr & 0x40 != 0 { row = 7 - row }
                let tileBase = unsignedTiles ? tile * 16 : 0x1000 + Int(Int8(truncatingIfNeeded: tile)) * 16
                let address = (attr & 0x08 != 0 ? 0x2000 : 0) + tileBase + row * 2
                let low = vram[address], high = vram[address + 1]
                let bit = attr & 0x20 != 0 ? px & 7 : 7 - (px & 7)
                let index = Int((high >> bit) & 1) << 1 | Int((low >> bit) & 1)
                bgIndex[x] = UInt8(index)
                bgPriority[x] = attr & 0x80 != 0
                out[x] = color ? color555(bgPalette, (attr & 7) * 4 + index) : GBPPU.shades[Int(bgp >> (index * 2)) & 3]
            }
        }
        if windowUsed { windowLine += 1 }

        // Sprites
        var count = 0
        if lcdc & 0x02 != 0 {
            let height = lcdc & 0x04 != 0 ? 16 : 8
            var visible: [Int] = []
            for i in 0..<40 {
                let top = Int(bus.oam[i * 4]) - 16
                if y >= top && y < top + height {
                    visible.append(i)
                    if visible.count == 10 { break }
                }
            }
            count = visible.count
            // The original model draws the sprite with the smaller X first; Color uses OAM order.
            if !color || opri & 1 != 0 {
                visible.sort { (bus.oam[$0 * 4 + 1], $0) < (bus.oam[$1 * 4 + 1], $1) }
            }
            for x in 0..<GBPPU.width { spriteDrawn[x] = false }
            let spritesAlwaysOnTop = color && !bgOn
            for i in visible {
                let top = Int(bus.oam[i * 4]) - 16
                let left = Int(bus.oam[i * 4 + 1]) - 8
                var tile = Int(bus.oam[i * 4 + 2])
                let attr = Int(bus.oam[i * 4 + 3])
                if height == 16 { tile &= 0xFE }
                var row = y - top
                if attr & 0x40 != 0 { row = height - 1 - row }
                let address = (color && attr & 0x08 != 0 ? 0x2000 : 0) + tile * 16 + row * 2
                let low = vram[address], high = vram[address + 1]
                for px in 0..<8 {
                    let x = left + px
                    guard x >= 0 && x < GBPPU.width, !spriteDrawn[x] else { continue }
                    let bit = attr & 0x20 != 0 ? px : 7 - px
                    let index = Int((high >> bit) & 1) << 1 | Int((low >> bit) & 1)
                    if index == 0 { continue }
                    spriteDrawn[x] = true
                    if !spritesAlwaysOnTop && bgIndex[x] != 0 && (attr & 0x80 != 0 || bgPriority[x]) { continue }
                    if color {
                        out[x] = color555(objPalette, (attr & 7) * 4 + index)
                    } else {
                        let palette = attr & 0x10 != 0 ? obp1 : obp0
                        out[x] = GBPPU.shades[Int(palette >> (index * 2)) & 3]
                    }
                }
            }
        }

        // Longer transfers delay the HBlank, as on hardware.
        transferLength = 172 + Int(scx & 7) + count * 6 + (windowUsed ? 6 : 0)
    }

    // MARK: - Save states

    func save(_ w: StateWriter) {
        for v in [lcdc, statEnables, scy, scx, ly, lyc, dma, bgp, obp0, obp1, wy, wx, bcps, ocps, opri] { w.write(v) }
        w.write(array: bgPalette); w.write(array: objPalette)
        w.write(Int32(mode)); w.write(Int32(dot)); w.write(Int32(transferLength)); w.write(Int32(windowLine))
        w.write(statLine); w.write(Int32(offDots))
    }

    func restore(_ r: StateReader) throws {
        lcdc = try r.read(); statEnables = try r.read(); scy = try r.read(); scx = try r.read()
        ly = try r.read(); lyc = try r.read(); dma = try r.read(); bgp = try r.read()
        obp0 = try r.read(); obp1 = try r.read(); wy = try r.read(); wx = try r.read()
        bcps = try r.read(); ocps = try r.read(); opri = try r.read()
        let bg = try r.readArray(), obj = try r.readArray()
        guard bg.count == 64, obj.count == 64 else { throw SaveStateError.truncated }
        bgPalette = bg; objPalette = obj
        mode = Int(try r.read() as Int32); dot = Int(try r.read() as Int32)
        transferLength = Int(try r.read() as Int32); windowLine = Int(try r.read() as Int32)
        statLine = try r.readBool(); offDots = Int(try r.read() as Int32)
    }
}
