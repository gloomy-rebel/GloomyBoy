/// Picture processing unit: video timing plus a scanline renderer for all six display modes.
public final class PPU {
    public static let width = 240
    public static let height = 160
    static let hdrawCycles: Int64 = 1006
    static let hblankCycles: Int64 = 226

    unowned(unsafe) let bus: Bus
    unowned(unsafe) let scheduler: Scheduler
    unowned(unsafe) let irq: InterruptController
    unowned(unsafe) var dma: DMAController!

    private let vram: UnsafeMutableRawPointer
    private let palette: UnsafeMutableRawPointer
    private let oam: UnsafeMutableRawPointer

    /// 240x160 pixels, 32-bit BGRA (little-endian 0xAARRGGBB).
    public let framebuffer = UnsafeMutablePointer<UInt32>.allocate(capacity: width * height)
    var frameReady = false
    private(set) var vcount = 0
    private var inHBlank = false

    // Internal affine reference points for BG2 and BG3 (signed 20.8 fixed point).
    private var refX: [Int32] = [0, 0]
    private var refY: [Int32] = [0, 0]

    // Scanline buffers. Bit 15 marks a transparent pixel.
    private static let transparent: UInt16 = 0x8000
    private let bgLines: [UnsafeMutablePointer<UInt16>]
    private let objColor = UnsafeMutablePointer<UInt16>.allocate(capacity: 240)
    private let objPriority = UnsafeMutablePointer<UInt8>.allocate(capacity: 240)
    private let objSemi = UnsafeMutablePointer<Bool>.allocate(capacity: 240)
    private let objWindow = UnsafeMutablePointer<Bool>.allocate(capacity: 240)

    /// BGR555 to BGRA8888.
    private static let colorLUT: [UInt32] = (0..<32768).map { c in
        let r = UInt32(c & 31), g = UInt32((c >> 5) & 31), b = UInt32((c >> 10) & 31)
        let r8 = (r << 3) | (r >> 2), g8 = (g << 3) | (g >> 2), b8 = (b << 3) | (b >> 2)
        return 0xFF00_0000 | r8 << 16 | g8 << 8 | b8
    }

    private static let objSizes: [[(Int, Int)]] = [
        [(8, 8), (16, 16), (32, 32), (64, 64)],
        [(16, 8), (32, 8), (32, 16), (64, 32)],
        [(8, 16), (8, 32), (16, 32), (32, 64)],
    ]

    init(bus: Bus, scheduler: Scheduler, irq: InterruptController) {
        self.bus = bus
        self.scheduler = scheduler
        self.irq = irq
        vram = bus.vram
        palette = bus.palette
        oam = bus.oam
        bgLines = (0..<4).map { _ in UnsafeMutablePointer<UInt16>.allocate(capacity: 240) }
        framebuffer.initialize(repeating: 0xFF00_0000, count: PPU.width * PPU.height)
    }

    deinit {
        framebuffer.deallocate()
        bgLines.forEach { $0.deallocate() }
        objColor.deallocate(); objPriority.deallocate(); objSemi.deallocate(); objWindow.deallocate()
    }

    // MARK: - Registers

    @inline(__always) private func reg(_ o: Int) -> UInt16 { bus.io16(o) }
    var dispcnt: UInt16 { reg(0) }
    /// DISPCNT bits 8-12 cleared here hide BG0-3 and OBJ, for debugging.
    var debugLayerMask: UInt16 = 0xFFFF
    var bitmapMode: Bool { dispcnt & 7 >= 3 }

    func read16(_ o: Int) -> UInt16 {
        switch o {
        case 0x00, 0x02, 0x04, 0x08, 0x0A, 0x0C, 0x0E, 0x48, 0x4A, 0x50, 0x52: return reg(o)
        case 0x06: return UInt16(vcount)
        default: return 0
        }
    }

    func write16(_ o: Int, _ v: UInt16) {
        switch o {
        case 0x04:
            bus.setIO16(o, (reg(o) & 0x0007) | (v & 0xFF38))
            updateVCountMatch(raiseIRQ: false)
        case 0x06: break
        case 0x28...0x2F, 0x38...0x3F:
            bus.setIO16(o, v)
            let bg = o >= 0x38 ? 1 : 0
            let base = 0x28 + bg * 0x10
            refX[bg] = signExtend28(UInt32(reg(base)) | UInt32(reg(base + 2)) << 16)
            refY[bg] = signExtend28(UInt32(reg(base + 4)) | UInt32(reg(base + 6)) << 16)
        default:
            bus.setIO16(o, v)
        }
    }

    @inline(__always) private func signExtend28(_ v: UInt32) -> Int32 {
        Int32(bitPattern: v << 4) >> 4
    }

    // MARK: - Timing

    func start() {
        vcount = 0
        inHBlank = false
        frameReady = false
        bus.setIO16(0x04, 0)
        scheduler.schedule(.ppu, at: scheduler.now + PPU.hdrawCycles)
    }

    func event(at time: Int64) {
        var stat = reg(0x04)
        if !inHBlank {
            inHBlank = true
            if vcount < PPU.height {
                renderLine(vcount)
                stepAffineReferences()
            }
            stat |= 0x0002
            bus.setIO16(0x04, stat)
            if stat & 0x0010 != 0 { irq.request(.hblank) }
            if vcount < PPU.height { dma.trigger(.hblank) }
            scheduler.schedule(.ppu, at: time + PPU.hblankCycles)
        } else {
            inHBlank = false
            stat &= ~0x0002
            vcount += 1
            if vcount == 228 { vcount = 0 }
            if vcount == PPU.height {
                stat |= 0x0001
                bus.setIO16(0x04, stat)
                if stat & 0x0008 != 0 { irq.request(.vblank) }
                dma.trigger(.vblank)
                reloadAffineReferences()
                frameReady = true
            } else if vcount == 227 {
                stat &= ~0x0001
            }
            bus.setIO16(0x04, stat)
            updateVCountMatch(raiseIRQ: true)
            scheduler.schedule(.ppu, at: time + PPU.hdrawCycles)
        }
    }

    private func updateVCountMatch(raiseIRQ: Bool) {
        var stat = reg(0x04)
        let wasMatch = stat & 0x0004 != 0
        if Int(stat >> 8) == vcount {
            stat |= 0x0004
            if raiseIRQ && !wasMatch && stat & 0x0020 != 0 { irq.request(.vcounter) }
        } else {
            stat &= ~0x0004
        }
        bus.setIO16(0x04, stat)
    }

    private func reloadAffineReferences() {
        for bg in 0..<2 {
            let base = 0x28 + bg * 0x10
            refX[bg] = signExtend28(UInt32(reg(base)) | UInt32(reg(base + 2)) << 16)
            refY[bg] = signExtend28(UInt32(reg(base + 4)) | UInt32(reg(base + 6)) << 16)
        }
    }

    private func stepAffineReferences() {
        for bg in 0..<2 {
            let base = 0x20 + bg * 0x10
            refX[bg] &+= Int32(Int16(bitPattern: reg(base + 2)))
            refY[bg] &+= Int32(Int16(bitPattern: reg(base + 6)))
        }
    }

    // MARK: - Memory helpers

    @inline(__always) private func vram8(_ o: Int) -> UInt8 { vram.load(fromByteOffset: o, as: UInt8.self) }
    @inline(__always) private func vram16(_ o: Int) -> UInt16 { vram.load(fromByteOffset: o, as: UInt16.self) }
    @inline(__always) private func bgPalette(_ i: Int) -> UInt16 { palette.load(fromByteOffset: i * 2, as: UInt16.self) & 0x7FFF }
    @inline(__always) private func objPalette(_ i: Int) -> UInt16 { palette.load(fromByteOffset: 0x200 + i * 2, as: UInt16.self) & 0x7FFF }
    @inline(__always) private func oam16(_ o: Int) -> UInt16 { oam.load(fromByteOffset: o, as: UInt16.self) }

    // MARK: - Scanline rendering

    private func renderLine(_ y: Int) {
        let out = framebuffer + y * PPU.width
        let control = dispcnt & debugLayerMask
        if control & 0x80 != 0 {
            out.update(repeating: 0xFFFF_FFFF, count: PPU.width)
            return
        }
        let mode = Int(control & 7)
        var enabledBGs: [Int] = []
        let mosaic = reg(0x4C)

        func enabled(_ bg: Int) -> Bool { control & (0x100 << UInt16(bg)) != 0 }

        switch mode {
        case 0:
            for bg in 0..<4 where enabled(bg) { renderText(bg, y, mosaic); enabledBGs.append(bg) }
        case 1:
            for bg in 0..<2 where enabled(bg) { renderText(bg, y, mosaic); enabledBGs.append(bg) }
            if enabled(2) { renderAffine(2, mosaic); enabledBGs.append(2) }
        case 2:
            for bg in 2..<4 where enabled(bg) { renderAffine(bg, mosaic); enabledBGs.append(bg) }
        case 3, 4, 5:
            if enabled(2) { renderBitmap(mode, control, mosaic); enabledBGs.append(2) }
        default:
            break
        }

        objColor.update(repeating: PPU.transparent, count: 240)
        objPriority.update(repeating: 4, count: 240)
        objSemi.update(repeating: false, count: 240)
        objWindow.update(repeating: false, count: 240)
        if control & 0x1000 != 0 { renderSprites(y, control, mosaic) }

        compose(y, out, control, enabledBGs)
    }

    private func renderText(_ bg: Int, _ y: Int, _ mosaic: UInt16) {
        let line = bgLines[bg]
        let cnt = reg(0x08 + bg * 2)
        let charBase = Int((cnt >> 2) & 3) * 0x4000
        let screenBase = Int((cnt >> 8) & 0x1F) * 0x800
        let color256 = cnt & 0x80 != 0
        let size = Int(cnt >> 14)
        let widthMask = size & 1 != 0 ? 511 : 255
        let heightMask = size & 2 != 0 ? 511 : 255
        let hofs = Int(reg(0x10 + bg * 4) & 0x1FF)
        let vofs = Int(reg(0x12 + bg * 4) & 0x1FF)
        let useMosaic = cnt & 0x40 != 0
        let mosaicH = useMosaic ? Int(mosaic & 0xF) + 1 : 1
        let mosaicV = useMosaic ? Int((mosaic >> 4) & 0xF) + 1 : 1

        let yy = y - y % mosaicV
        let sy = (yy + vofs) & heightMask
        let rowBlock = sy >= 256 ? (size == 3 ? 2 : 1) : 0
        let rowBase = screenBase + rowBlock * 0x800 + ((sy & 255) >> 3) * 64

        var x = 0
        while x < 240 {
            if mosaicH > 1 && x % mosaicH != 0 {
                line[x] = line[x - 1]
                x += 1
                continue
            }
            let sx = (x + hofs) & widthMask
            let entryAddr = rowBase + (sx >= 256 ? 0x800 : 0) + ((sx & 255) >> 3) * 2
            let entry = Int(vram16(entryAddr))
            let tile = entry & 0x3FF
            let tx = entry & 0x400 != 0 ? 7 - (sx & 7) : sx & 7
            let ty = entry & 0x800 != 0 ? 7 - (sy & 7) : sy & 7
            if color256 {
                let addr = charBase + tile * 64 + ty * 8 + tx
                let index = addr < 0x10000 ? Int(vram8(addr)) : 0
                line[x] = index == 0 ? PPU.transparent : bgPalette(index)
            } else {
                let addr = charBase + tile * 32 + ty * 4 + (tx >> 1)
                let byte = addr < 0x10000 ? Int(vram8(addr)) : 0
                let index = tx & 1 != 0 ? byte >> 4 : byte & 0xF
                line[x] = index == 0 ? PPU.transparent : bgPalette((entry >> 12) * 16 + index)
            }
            x += 1
        }
    }

    private func renderAffine(_ bg: Int, _ mosaic: UInt16) {
        let line = bgLines[bg]
        let cnt = reg(0x08 + bg * 2)
        let charBase = Int((cnt >> 2) & 3) * 0x4000
        let screenBase = Int((cnt >> 8) & 0x1F) * 0x800
        let size = 128 << Int(cnt >> 14)
        let wrap = cnt & 0x2000 != 0
        let params = 0x20 + (bg - 2) * 0x10
        let pa = Int32(Int16(bitPattern: reg(params)))
        let pc = Int32(Int16(bitPattern: reg(params + 4)))
        let mosaicH = cnt & 0x40 != 0 ? Int(mosaic & 0xF) + 1 : 1
        var fx = refX[bg - 2]
        var fy = refY[bg - 2]
        let tilesPerRow = size >> 3

        for x in 0..<240 {
            defer { fx &+= pa; fy &+= pc }
            if mosaicH > 1 && x % mosaicH != 0 { line[x] = line[x - 1]; continue }
            var px = Int(fx >> 8), py = Int(fy >> 8)
            if wrap {
                px &= size - 1; py &= size - 1
            } else if px < 0 || py < 0 || px >= size || py >= size {
                line[x] = PPU.transparent
                continue
            }
            let tile = Int(vram8(screenBase + (py >> 3) * tilesPerRow + (px >> 3)))
            let index = Int(vram8(charBase + tile * 64 + (py & 7) * 8 + (px & 7)))
            line[x] = index == 0 ? PPU.transparent : bgPalette(index)
        }
    }

    private func renderBitmap(_ mode: Int, _ control: UInt16, _ mosaic: UInt16) {
        let line = bgLines[2]
        let pa = Int32(Int16(bitPattern: reg(0x20)))
        let pc = Int32(Int16(bitPattern: reg(0x24)))
        var fx = refX[0], fy = refY[0]
        let page = control & 0x10 != 0 ? 0xA000 : 0
        let (w, h) = mode == 5 ? (160, 128) : (240, 160)
        let mosaicH = reg(0x0C) & 0x40 != 0 ? Int(mosaic & 0xF) + 1 : 1

        for x in 0..<240 {
            defer { fx &+= pa; fy &+= pc }
            if mosaicH > 1 && x % mosaicH != 0 { line[x] = line[x - 1]; continue }
            let px = Int(fx >> 8), py = Int(fy >> 8)
            guard px >= 0 && py >= 0 && px < w && py < h else { line[x] = PPU.transparent; continue }
            switch mode {
            case 3: line[x] = vram16((py * 240 + px) * 2) & 0x7FFF
            case 4:
                let index = Int(vram8(page + py * 240 + px))
                line[x] = index == 0 ? PPU.transparent : bgPalette(index)
            default: line[x] = vram16(page + (py * 160 + px) * 2) & 0x7FFF
            }
        }
    }

    private func renderSprites(_ y: Int, _ control: UInt16, _ mosaic: UInt16) {
        let oneDimensional = control & 0x40 != 0
        let bitmap = control & 7 >= 3
        let mosaicV = Int((mosaic >> 12) & 0xF) + 1
        let mosaicH = Int((mosaic >> 8) & 0xF) + 1

        for i in 0..<128 {
            let a0 = Int(oam16(i * 8))
            let affine = a0 & 0x100 != 0
            if !affine && a0 & 0x200 != 0 { continue }
            let objMode = (a0 >> 10) & 3
            if objMode == 3 { continue }
            let shape = a0 >> 14
            if shape == 3 { continue }
            let a1 = Int(oam16(i * 8 + 2))
            let a2 = Int(oam16(i * 8 + 4))
            let (w, h) = PPU.objSizes[shape][a1 >> 14]
            let doubleSize = affine && a0 & 0x200 != 0
            let bw = doubleSize ? w * 2 : w
            let bh = doubleSize ? h * 2 : h

            var dy = (y - (a0 & 0xFF)) & 0xFF
            if dy >= bh { continue }
            let useMosaic = a0 & 0x1000 != 0
            if useMosaic { dy -= dy % mosaicV }
            var sx = a1 & 0x1FF
            if sx >= 256 { sx -= 512 }
            let tileBase = a2 & 0x3FF
            if bitmap && tileBase < 512 { continue }
            let priority = UInt8((a2 >> 10) & 3)
            let paletteBank = (a2 >> 12) * 16
            let color256 = a0 & 0x2000 != 0
            let rowStride = oneDimensional ? (w >> 3) * (color256 ? 2 : 1) : 32

            var pa = 256, pb = 0, pc = 0, pd = 256
            if affine {
                let p = ((a1 >> 9) & 0x1F) * 32
                pa = Int(Int16(bitPattern: oam16(p + 6)))
                pb = Int(Int16(bitPattern: oam16(p + 14)))
                pc = Int(Int16(bitPattern: oam16(p + 22)))
                pd = Int(Int16(bitPattern: oam16(p + 30)))
            }
            let hflip = !affine && a1 & 0x1000 != 0
            let vflip = !affine && a1 & 0x2000 != 0

            for px in 0..<bw {
                let x = sx + px
                if x < 0 || x >= 240 { continue }
                var tx: Int, ty: Int
                if affine {
                    let cx = px - bw / 2, cy = dy - bh / 2
                    tx = ((pa * cx + pb * cy) >> 8) + w / 2
                    ty = ((pc * cx + pd * cy) >> 8) + h / 2
                    if tx < 0 || ty < 0 || tx >= w || ty >= h { continue }
                } else {
                    tx = hflip ? w - 1 - px : px
                    ty = vflip ? h - 1 - dy : dy
                }
                if useMosaic && mosaicH > 1 { tx -= tx % mosaicH }

                let index: Int
                if color256 {
                    let tile = tileBase + (ty >> 3) * rowStride + (tx >> 3) * 2
                    index = Int(vram8(0x10000 + (tile & 0x3FF) * 32 + (ty & 7) * 8 + (tx & 7)))
                } else {
                    let tile = tileBase + (ty >> 3) * rowStride + (tx >> 3)
                    let byte = Int(vram8(0x10000 + (tile & 0x3FF) * 32 + (ty & 7) * 4 + ((tx & 7) >> 1)))
                    index = tx & 1 != 0 ? byte >> 4 : byte & 0xF
                }
                if index == 0 { continue }
                if objMode == 2 { objWindow[x] = true; continue }
                if priority < objPriority[x] {
                    objColor[x] = color256 ? objPalette(index) : objPalette(paletteBank + index)
                    objPriority[x] = priority
                    objSemi[x] = objMode == 1
                }
            }
        }
    }

    // MARK: - Composition: windows, priorities, blending

    @inline(__always) private static func inRange(_ v: Int, _ start: Int, _ end: Int, _ limit: Int) -> Bool {
        if start <= end { return v >= start && v < min(end, limit) }
        return v >= start || v < end
    }

    private func compose(_ y: Int, _ out: UnsafeMutablePointer<UInt32>, _ control: UInt16, _ bgs: [Int]) {
        let backdrop = bgPalette(0)
        let bldcnt = Int(reg(0x50))
        let blendMode = (bldcnt >> 6) & 3
        let target1 = bldcnt & 0x3F
        let target2 = (bldcnt >> 8) & 0x3F
        let alpha = reg(0x52)
        let eva = min(16, Int(alpha & 0x1F)), evb = min(16, Int((alpha >> 8) & 0x1F))
        let evy = min(16, Int(reg(0x54) & 0x1F))

        // Layers in drawing order: for each priority, OBJ first, then BGs by index.
        var bgOrder: [(bg: Int, priority: Int)] = bgs.map { ($0, Int(reg(0x08 + $0 * 2) & 3)) }
        bgOrder.sort { $0.priority != $1.priority ? $0.priority < $1.priority : $0.bg < $1.bg }

        let windowsOn = control & 0xE000 != 0
        let winin = Int(reg(0x48)), winout = Int(reg(0x4A))
        let win0 = control & 0x2000 != 0 && windowContainsLine(0x44, y)
        let win1 = control & 0x4000 != 0 && windowContainsLine(0x46, y)
        let objWinOn = control & 0x8000 != 0 && control & 0x1000 != 0
        let w0h = Int(reg(0x40)), w1h = Int(reg(0x42))
        let objOn = control & 0x1000 != 0

        for x in 0..<240 {
            var mask = 0x3F
            if windowsOn {
                if win0 && PPU.inRange(x, w0h >> 8, w0h & 0xFF, 240) {
                    mask = winin & 0x3F
                } else if win1 && PPU.inRange(x, w1h >> 8, w1h & 0xFF, 240) {
                    mask = (winin >> 8) & 0x3F
                } else if objWinOn && objWindow[x] {
                    mask = (winout >> 8) & 0x3F
                } else {
                    mask = winout & 0x3F
                }
            }

            var topColor = backdrop, topLayer = 5
            var lowColor = backdrop, lowLayer = 5
            var found = 0
            let objVisible = objOn && mask & 0x10 != 0 && objColor[x] & PPU.transparent == 0
            let objPrio = Int(objPriority[x])
            var bi = 0
            outer: for p in 0..<4 {
                if objVisible && objPrio == p {
                    if found == 0 { topColor = objColor[x]; topLayer = 4 } else { lowColor = objColor[x]; lowLayer = 4 }
                    found += 1
                    if found == 2 { break outer }
                }
                while bi < bgOrder.count && bgOrder[bi].priority == p {
                    let bg = bgOrder[bi].bg
                    bi += 1
                    guard mask & (1 << bg) != 0 else { continue }
                    let c = bgLines[bg][x]
                    if c & PPU.transparent != 0 { continue }
                    if found == 0 { topColor = c; topLayer = bg } else { lowColor = c; lowLayer = bg }
                    found += 1
                    if found == 2 { break outer }
                }
            }

            var color = topColor
            let effects = mask & 0x20 != 0
            if topLayer == 4 && objSemi[x] && target2 & (1 << lowLayer) != 0 {
                color = PPU.blend(topColor, lowColor, eva, evb)
            } else if effects && target1 & (1 << topLayer) != 0 {
                switch blendMode {
                case 1: if target2 & (1 << lowLayer) != 0 { color = PPU.blend(topColor, lowColor, eva, evb) }
                case 2: color = PPU.brighten(topColor, evy)
                case 3: color = PPU.darken(topColor, evy)
                default: break
                }
            }
            out[x] = PPU.colorLUT[Int(color)]
        }
    }

    private func windowContainsLine(_ vReg: Int, _ y: Int) -> Bool {
        let v = Int(reg(vReg))
        return PPU.inRange(y, v >> 8, v & 0xFF, 228)
    }

    @inline(__always) private static func blend(_ a: UInt16, _ b: UInt16, _ eva: Int, _ evb: Int) -> UInt16 {
        let a = Int(a), b = Int(b)
        let r = min(31, ((a & 31) * eva + (b & 31) * evb) >> 4)
        let g = min(31, (((a >> 5) & 31) * eva + ((b >> 5) & 31) * evb) >> 4)
        let bl = min(31, (((a >> 10) & 31) * eva + ((b >> 10) & 31) * evb) >> 4)
        return UInt16(r | g << 5 | bl << 10)
    }

    /// Applies `adjust` to each 5-bit channel of a BGR555 color.
    @inline(__always) private static func mapChannels(_ c: UInt16, _ adjust: (Int) -> Int) -> UInt16 {
        let c = Int(c)
        return UInt16(adjust(c & 31) | adjust((c >> 5) & 31) << 5 | adjust((c >> 10) & 31) << 10)
    }

    // In Swift `>>` binds tighter than `*`, so the products need their parentheses.
    @inline(__always) private static func brighten(_ c: UInt16, _ evy: Int) -> UInt16 {
        mapChannels(c) { $0 + (((31 - $0) * evy) >> 4) }
    }

    @inline(__always) private static func darken(_ c: UInt16, _ evy: Int) -> UInt16 {
        mapChannels(c) { $0 - (($0 * evy) >> 4) }
    }

    // MARK: - Save state

    func save(_ w: StateWriter) {
        w.write(Int32(vcount)); w.write(inHBlank)
        for i in 0..<2 { w.write(refX[i]); w.write(refY[i]) }
    }

    func load(_ r: StateReader) throws {
        vcount = Int(try r.read() as Int32); inHBlank = try r.readBool()
        for i in 0..<2 { refX[i] = try r.read(); refY[i] = try r.read() }
    }
}
