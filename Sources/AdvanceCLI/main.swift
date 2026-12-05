import AdvanceCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Headless runner for testing and benchmarking.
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
}

func usage() -> Never {
    print("""
    usage: advance-cli <rom.gba> [options]
      --frames N        frames to run (default 60)
      --png FILE        write the last frame as a PNG
      --hash            print a hash of the last frame
      --regs            print CPU registers at the end
      --bench           report emulation speed
      --bios FILE       use a BIOS dump instead of the built-in BIOS
      --boot-logo       with --bios, run the BIOS intro
      --press KEYS@F[+N]  hold buttons from frame F (for N frames, or to the end),
                          e.g. start,a@120 or down@60+2; may be repeated
    """)
    exit(2)
}

func parse() -> Options {
    var o = Options()
    var args = CommandLine.arguments.dropFirst()
    while let a = args.popFirst() {
        switch a {
        case "--frames": o.frames = Int(args.popFirst() ?? "") ?? { usage() }()
        case "--png": o.png = URL(fileURLWithPath: args.popFirst() ?? { usage() }())
        case "--bios": o.bios = URL(fileURLWithPath: args.popFirst() ?? { usage() }())
        case "--hash": o.hash = true
        case "--regs": o.regs = true
        case "--bench": o.bench = true
        case "--boot-logo": o.bootLogo = true
        case "--press":
            let spec = args.popFirst() ?? { usage() }()
            let parts = spec.split(separator: "@")
            var buttons: GBAButtons = []
            for name in parts[0].split(separator: ",") {
                guard let b = GBAButtons.all.first(where: { $0.name.lowercased() == name.lowercased() }) else { usage() }
                buttons.insert(b.button)
            }
            let timing = parts.count > 1 ? parts[1].split(separator: "+") : []
            let from = timing.first.map { Int($0) ?? { usage() }() } ?? 0
            let length = timing.count > 1 ? Int(timing[1]) ?? { usage() }() : Int.max - from
            o.presses.append((buttons, from..<(from + length)))
        case "-h", "--help": usage()
        default:
            if a.hasPrefix("-") || o.rom != nil { usage() }
            o.rom = URL(fileURLWithPath: a)
        }
    }
    if o.rom == nil { usage() }
    return o
}

func writePNG(_ pixels: UnsafePointer<UInt32>, to url: URL) throws {
    let data = Data(bytes: pixels, count: PPU.width * PPU.height * 4)
    guard let provider = CGDataProvider(data: data as CFData),
          let image = CGImage(width: PPU.width, height: PPU.height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: PPU.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
}

func fnv1a(_ p: UnsafePointer<UInt32>, count: Int) -> UInt64 {
    var h: UInt64 = 0xCBF2_9CE4_8422_2325
    for i in 0..<count {
        h ^= UInt64(p[i] & 0x00FF_FFFF)
        h &*= 0x0000_0100_0000_01B3
    }
    return h
}

let options = parse()
let scratchL = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
let scratchR = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
do {
    let cart = try Cartridge(url: options.rom!)
    let bios = try options.bios.map { try BIOSImage.load(url: $0) }
    let gba = try GBA(cartridge: cart, bios: bios, skipBootLogo: !options.bootLogo)
    print("ROM: \"\(cart.title)\" [\(cart.gameCode)] \(cart.romSize) bytes, save: \(cart.backupType.rawValue)")

    let start = DispatchTime.now()
    for frame in 0..<options.frames {
        gba.setButtons(options.presses.reduce(into: GBAButtons()) { held, p in
            if p.frames.contains(frame) { held.formUnion(p.buttons) }
        })
        gba.runFrame()
        _ = gba.audio.pop(left: scratchL, right: scratchR, count: 4096)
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
    if let png = options.png {
        try writePNG(gba.framebuffer, to: png)
        print("wrote \(png.path)")
    }
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
