import GloomyBoyCore
import GloomyBoyColorCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Headless runner for testing, debugging and benchmarking.
struct Options {
    var rom: URL?
    var bios: URL?
    var frames = 60
    var png: URL?
    var bench = false
    var hash = false
    var regs = false
    var bootLogo = false
    /// Buttons held over frame ranges; ranges may overlap.
    var presses: [(buttons: GBAButtons, frames: Range<Int>)] = []
    var save: URL?
    var stateIn: URL?
    var stateOut: URL?
    var rtc: Date?
    var pngEvery = 0
    var pngDir: URL?
    var dumpOAM = false
    var dumpIO = false
    var wav: URL?
    var hide: Set<Int> = []
    var cheats: [String] = []
    var peek: [UInt32] = []
    var serial = false
}

func usage() -> Never {
    print("""
    usage: gloomyboy-cli <rom.gba> [options]
      --frames N          frames to run (default 60)
      --png FILE          write the last frame as a PNG
      --png-every N DIR   also write every Nth frame to DIR/frame-NNNNN.png
      --hash              print a hash of the last frame
      --regs              print CPU registers at the end
      --dump-oam          print the visible sprites at the end
      --dump-io           print the display, sound and interrupt registers at the end
      --wav FILE          write the audio output (32768 Hz stereo, 16-bit)
      --hide LAYERS       do not draw these layers, e.g. bg0,obj (for debugging)
      --bench             report emulation speed
      --bios FILE         use a BIOS dump instead of the built-in BIOS
      --boot-logo         with --bios, run the BIOS intro
      --press KEYS@F[+N]  hold buttons from frame F (for N frames, or to the end),
                          e.g. start,a@120 or down@60+2; may be repeated
      --input FILE        button script: lines of "FRAME KEYS[+N]"; FRAME may be +D,
                          meaning D frames after the previous line; # starts a comment
      --save FILE         load battery save FILE if it exists, and write it at the end
      --state-in FILE     load a save state before running (frame numbers continue from it)
      --state-out FILE    write a save state at the end
      --rtc TIME          start the cartridge clock at TIME (yyyy-MM-ddTHH:mm:ss) and advance
                          it with emulated time, for repeatable runs
      --cheat CODE        apply a CodeBreaker, GameShark v1/v2 or Action Replay MAX cheat;
                          separate its lines with ";", e.g. "82025D5A 0063"; may be repeated
      --peek ADDR         print the halfword at ADDR (hex) at the end; may be repeated
    """)
    exit(2)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(2)
}

func parseButtons(_ text: Substring) -> GBAButtons {
    var buttons: GBAButtons = []
    for name in text.split(separator: ",") {
        guard let b = GBAButtons.all.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            fail("unknown button \(name)")
        }
        buttons.insert(b.button)
    }
    return buttons
}

func integer(_ s: Substring) -> Int { Int(s) ?? { fail("not a number: \(s)") }() }

/// A press of `keys` from frame `from`, for `length` frames or to the end.
func press(keys: Substring, from: Int, length: Substring?) -> (buttons: GBAButtons, frames: Range<Int>) {
    let n = length.map(integer) ?? (Int.max - from)
    return (parseButtons(keys), from..<(from + n))
}

func loadScript(_ url: URL) -> [(buttons: GBAButtons, frames: Range<Int>)] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { fail("cannot read \(url.path)") }
    var result: [(buttons: GBAButtons, frames: Range<Int>)] = []
    var last = 0
    for (lineNumber, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if fields.isEmpty { continue }
        guard fields.count == 2 else { fail("\(url.lastPathComponent):\(lineNumber + 1): expected FRAME KEYS[+N]") }
        let f = fields[0]
        let frame = f.hasPrefix("+") ? last + integer(f.dropFirst()) : integer(f)
        last = frame
        let parts = fields[1].split(separator: "+", maxSplits: 1)
        result.append(press(keys: parts[0], from: frame, length: parts.count > 1 ? parts[1] : nil))
    }
    return result
}

func parse() -> Options {
    var o = Options()
    var args = CommandLine.arguments.dropFirst()
    func value() -> String { args.popFirst() ?? { usage() }() }
    while let a = args.popFirst() {
        switch a {
        case "--frames": o.frames = integer(Substring(value()))
        case "--png": o.png = URL(fileURLWithPath: value())
        case "--png-every":
            o.pngEvery = integer(Substring(value()))
            o.pngDir = URL(fileURLWithPath: value())
        case "--bios": o.bios = URL(fileURLWithPath: value())
        case "--hash": o.hash = true
        case "--regs": o.regs = true
        case "--dump-oam": o.dumpOAM = true
        case "--dump-io": o.dumpIO = true
        case "--wav": o.wav = URL(fileURLWithPath: value())
        case "--hide":
            for name in value().split(separator: ",") {
                let layers = ["bg0": 0, "bg1": 1, "bg2": 2, "bg3": 3, "obj": 4]
                o.hide.insert(layers[name.lowercased()] ?? { fail("unknown layer \(name)") }())
            }
        case "--bench": o.bench = true
        case "--serial": o.serial = true
        case "--boot-logo": o.bootLogo = true
        case "--press":
            let parts = value().split(separator: "@")
            let timing = parts.count > 1 ? parts[1].split(separator: "+") : []
            o.presses.append(press(keys: parts[0], from: timing.first.map(integer) ?? 0,
                                   length: timing.count > 1 ? timing[1] : nil))
        case "--input": o.presses += loadScript(URL(fileURLWithPath: value()))
        case "--cheat": o.cheats.append(value())
        case "--peek":
            let text = value()
            let digits = text.hasPrefix("0x") || text.hasPrefix("0X") ? String(text.dropFirst(2)) : text
            o.peek.append(UInt32(digits, radix: 16) ?? { fail("bad address \(text)") }())
        case "--save": o.save = URL(fileURLWithPath: value())
        case "--state-in": o.stateIn = URL(fileURLWithPath: value())
        case "--state-out": o.stateOut = URL(fileURLWithPath: value())
        case "--rtc":
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            let text = value()
            o.rtc = f.date(from: text) ?? { fail("bad time \(text), expected yyyy-MM-ddTHH:mm:ss") }()
        case "-h", "--help": usage()
        default:
            if a.hasPrefix("-") || o.rom != nil { usage() }
            o.rom = URL(fileURLWithPath: a)
        }
    }
    if o.rom == nil { usage() }
    return o
}

func writePNG(_ pixels: UnsafePointer<UInt32>, to url: URL, width: Int = PPU.width, height: Int = PPU.height) throws {
    let data = Data(bytes: pixels, count: width * height * 4)
    guard let provider = CGDataProvider(data: data as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}

func writeWAV(left: [Float], right: [Float], to url: URL) throws {
    let rate: UInt32 = 32768
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let bytes = UInt32(left.count * 4)
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
    d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(2); u32(rate); u32(rate * 4); u16(4); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(bytes)
    for i in 0..<left.count {
        for s in [left[i], right[i]] { u16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
    }
    try d.write(to: url)
}

func fnv1a(_ p: UnsafePointer<UInt32>, count: Int) -> UInt64 {
    var h: UInt64 = 0xCBF2_9CE4_8422_2325
    for i in 0..<count {
        h ^= UInt64(p[i] & 0x00FF_FFFF)
        h &*= 0x0000_0100_0000_01B3
    }
    return h
}

func hex(_ v: UInt16) -> String { String(format: "%04x", v) }

func dumpOAM(_ gba: GBA) {
    let sizes = [[(8, 8), (16, 16), (32, 32), (64, 64)], [(16, 8), (32, 8), (32, 16), (64, 32)],
                 [(8, 16), (8, 32), (16, 32), (32, 64)]]
    let modes = ["normal", "semi  ", "objwin", "bad   "]
    for i in 0..<128 {
        let a0 = Int(gba.debugRead16(0x0700_0000 + UInt32(i * 8)))
        let a1 = Int(gba.debugRead16(0x0700_0002 + UInt32(i * 8)))
        let a2 = Int(gba.debugRead16(0x0700_0004 + UInt32(i * 8)))
        let affine = a0 & 0x100 != 0
        if !affine && a0 & 0x200 != 0 { continue }
        let shape = a0 >> 14
        let (w, h) = shape < 3 ? sizes[shape][a1 >> 14] : (0, 0)
        var x = a1 & 0x1FF
        if x >= 256 { x -= 512 }
        let scale = affine && a0 & 0x200 != 0 ? 2 : 1
        let y = a0 & 0xFF
        let onScreen = x + w * scale > 0 && x < 240 && (y < 160 || y + h * scale > 256)
        if !onScreen { continue }
        var line = "obj \(String(format: "%3d", i))  x \(String(format: "%4d", x)) y \(String(format: "%3d", a0 & 0xFF))"
        line += "  \(w)x\(h)  \(modes[(a0 >> 10) & 3])  prio \((a2 >> 10) & 3)  tile \(a2 & 0x3FF)  pal \(a2 >> 12)"
        if affine { line += "  affine \((a1 >> 9) & 0x1F)\(a0 & 0x200 != 0 ? " double" : "")" }
        if a0 & 0x2000 != 0 { line += "  256-color" }
        if a0 & 0x1000 != 0 { line += "  mosaic" }
        print(line + "  [\(hex(UInt16(a0))) \(hex(UInt16(a1))) \(hex(UInt16(a2)))]")
    }
}

func dumpIO(_ gba: GBA) {
    let regs: [(String, UInt32)] = [
        ("DISPCNT", 0x00), ("BG0CNT", 0x08), ("BG1CNT", 0x0A), ("BG2CNT", 0x0C), ("BG3CNT", 0x0E),
        ("BG0HOFS", 0x10), ("BG0VOFS", 0x12), ("BG1HOFS", 0x14), ("BG1VOFS", 0x16),
        ("BG2HOFS", 0x18), ("BG2VOFS", 0x1A), ("BG3HOFS", 0x1C), ("BG3VOFS", 0x1E),
        ("WIN0H", 0x40), ("WIN1H", 0x42), ("WIN0V", 0x44), ("WIN1V", 0x46), ("WININ", 0x48), ("WINOUT", 0x4A),
        ("MOSAIC", 0x4C), ("BLDCNT", 0x50), ("BLDALPHA", 0x52), ("BLDY", 0x54),
        ("SOUNDCNT_L", 0x80), ("SOUNDCNT_H", 0x82), ("SOUNDCNT_X", 0x84), ("SOUNDBIAS", 0x88),
        ("TM0CNT_L", 0x100), ("TM0CNT_H", 0x102), ("TM1CNT_L", 0x104), ("TM1CNT_H", 0x106),
        ("IE", 0x200), ("IF", 0x202), ("WAITCNT", 0x204), ("IME", 0x208),
    ]
    for (i, (name, offset)) in regs.enumerated() {
        let cell = name.padding(toLength: 11, withPad: " ", startingAt: 0) + hex(gba.debugRead16(0x0400_0000 + offset))
        print(cell, terminator: i % 5 == 4 ? "\n" : "   ")
    }
    print()
}

let options = parse()
let chunk = 4096
let scratchL = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
let scratchR = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
var wavL: [Float] = [], wavR: [Float] = []

/// Runs a Game Boy or Game Boy Color ROM with the options that apply to it.
func runGameBoy() throws {
    let cart = try GBCartridge(url: options.rom!)
    let gb = GameBoy(cartridge: cart)
    defer { withExtendedLifetime(gb) {} }
    print("ROM: \"\(cart.title)\" \(gb.isColor ? "Game Boy Color" : "Game Boy"), type 0x\(String(cart.cartridgeType, radix: 16)), "
          + "\(cart.romSize) bytes" + (cart.hasBattery ? ", battery" : "") + (cart.hasClock ? ", clock" : ""))

    if let url = options.save, cart.hasBattery, let data = try? Data(contentsOf: url) { cart.loadRAM([UInt8](data)) }
    gb.cheats = options.cheats.enumerated().map { index, text in
        do { return try GameSharkCode(text) } catch { fail("cheat \(index + 1): \(error)") }
    }
    if let url = options.stateIn { try gb.loadState([UInt8](Data(contentsOf: url))) }
    if let start = options.rtc, let clock = cart.clock {
        let firstFrame = gb.frameCount
        clock.now = { start.addingTimeInterval(Double(gb.frameCount - firstFrame) / GameBoy.framesPerSecond) }
    }
    if let dir = options.pngDir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    let w = GameBoy.screenWidth, h = GameBoy.screenHeight
    let first = gb.frameCount
    let start = DispatchTime.now()
    for _ in 0..<options.frames {
        let frame = gb.frameCount
        let held = options.presses.reduce(into: GBAButtons()) { held, p in
            if p.frames.contains(frame) { held.formUnion(p.buttons) }
        }
        gb.setButtons(GBButtons(rawValue: UInt8(truncatingIfNeeded: held.rawValue)))
        gb.runFrame()
        while true {
            let n = gb.audio.pop(left: scratchL, right: scratchR, count: chunk)
            if options.wav != nil && n > 0 {
                wavL.append(contentsOf: UnsafeBufferPointer(start: scratchL, count: n))
                wavR.append(contentsOf: UnsafeBufferPointer(start: scratchR, count: n))
            }
            if n < chunk { break }
        }
        if let dir = options.pngDir, options.pngEvery > 0, (frame + 1 - first) % options.pngEvery == 0 {
            try writePNG(gb.framebuffer, to: dir.appendingPathComponent(String(format: "frame-%05d.png", frame + 1)), width: w, height: h)
        }
    }
    let seconds = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9

    if options.bench {
        let fps = Double(options.frames) / seconds
        print(String(format: "%d frames in %.2f s: %.1f fps (%.1fx real time)", options.frames, seconds, fps, fps / GameBoy.framesPerSecond))
    }
    if options.hash { print(String(format: "frame hash: %016llx", fnv1a(gb.framebuffer, count: w * h))) }
    if options.regs {
        let names = ["AF", "BC", "DE", "HL", "SP", "PC"]
        print(zip(names, gb.registers).map { "\($0) \(hex($1))" }.joined(separator: "  "))
    }
    for address in options.peek { print(String(format: "%04x: %02x", address, gb.peek(UInt16(truncatingIfNeeded: address)))) }
    if options.serial { print("serial: " + String(decoding: gb.serialOutput, as: UTF8.self)) }
    if let png = options.png {
        try writePNG(gb.framebuffer, to: png, width: w, height: h)
        print("wrote \(png.path)")
    }
    if let url = options.wav {
        try writeWAV(left: wavL, right: wavR, to: url)
        print(String(format: "wrote %@: %.1f s", url.path, Double(wavL.count) / 32768))
    }
    if let url = options.save, cart.hasBattery { try Data(cart.ram).write(to: url) }
    if let url = options.stateOut { try Data(gb.saveState()).write(to: url) }
}

do {
    if ["gb", "gbc"].contains(options.rom!.pathExtension.lowercased()) {
        try runGameBoy()
        exit(0)
    }
    let cart = try Cartridge(url: options.rom!)
    let bios = try options.bios.map { try BIOSImage.load(url: $0) }
    let gba = try GBA(cartridge: cart, bios: bios, skipBootLogo: !options.bootLogo)
    print("ROM: \"\(cart.title)\" [\(cart.gameCode)] \(cart.romSize) bytes, save: \(cart.backupType.rawValue)"
          + (cart.gpio != nil ? ", RTC" : ""))

    if let url = options.save, let backup = cart.backup, let data = try? Data(contentsOf: url) {
        backup.load([UInt8](data))
    }
    gba.hiddenLayers = options.hide
    gba.cheats = options.cheats.enumerated().map { index, text in
        do { return try CheatCode(text) } catch { fail("cheat \(index + 1): \(error)") }
    }
    if let url = options.stateIn { try gba.loadState([UInt8](Data(contentsOf: url))) }
    if let start = options.rtc, let rtc = cart.gpio?.rtc {
        let firstFrame = gba.frameCount
        rtc.offset = 0
        rtc.clock = { start.addingTimeInterval(Double(gba.frameCount - firstFrame) / GBA.framesPerSecond) }
    }
    if let dir = options.pngDir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    let first = gba.frameCount
    let start = DispatchTime.now()
    for _ in 0..<options.frames {
        let frame = gba.frameCount
        gba.setButtons(options.presses.reduce(into: GBAButtons()) { held, p in
            if p.frames.contains(frame) { held.formUnion(p.buttons) }
        })
        gba.runFrame()
        while true {
            let n = gba.audio.pop(left: scratchL, right: scratchR, count: chunk)
            if options.wav != nil && n > 0 {
                wavL.append(contentsOf: UnsafeBufferPointer(start: scratchL, count: n))
                wavR.append(contentsOf: UnsafeBufferPointer(start: scratchR, count: n))
            }
            if n < chunk { break }
        }
        if let dir = options.pngDir, options.pngEvery > 0, (frame + 1 - first) % options.pngEvery == 0 {
            try writePNG(gba.framebuffer, to: dir.appendingPathComponent(String(format: "frame-%05d.png", frame + 1)))
        }
    }
    let seconds = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9

    if options.bench {
        let fps = Double(options.frames) / seconds
        print(String(format: "%d frames in %.2f s: %.1f fps (%.1fx real time)", options.frames, seconds, fps, fps / GBA.framesPerSecond))
    }
    if options.hash {
        print(String(format: "frame hash: %016llx", fnv1a(gba.framebuffer, count: PPU.width * PPU.height)))
    }
    if options.regs {
        let state = gba.debugState
        for (i, v) in state.registers.enumerated() { print(String(format: "r%-2d %08x", i, v), terminator: i % 4 == 3 ? "\n" : "   ") }
        print(String(format: "cpsr %08x  halted %@", state.cpsr, state.halted ? "yes" : "no"))
    }
    for address in options.peek { print(String(format: "%08x: %04x", address, gba.peek16(address))) }
    if options.dumpIO { dumpIO(gba) }
    if options.dumpOAM { dumpOAM(gba) }
    if let png = options.png {
        try writePNG(gba.framebuffer, to: png)
        print("wrote \(png.path)")
    }
    if let url = options.wav {
        try writeWAV(left: wavL, right: wavR, to: url)
        var peak: Float = 0, sum: Double = 0
        for i in 0..<wavL.count {
            peak = max(peak, abs(wavL[i]), abs(wavR[i]))
            sum += Double(wavL[i] * wavL[i] + wavR[i] * wavR[i])
        }
        let rms = (sum / Double(max(1, wavL.count * 2))).squareRoot()
        print(String(format: "wrote %@: %.1f s, peak %.3f, rms %.4f", url.path, Double(wavL.count) / 32768, peak, rms))
    }
    if let url = options.save, let backup = cart.backup {
        try Data(backup.saveData).write(to: url)
    }
    if let url = options.stateOut { try Data(gba.saveState()).write(to: url) }
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
