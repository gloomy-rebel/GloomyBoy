import AppKit

/// Draws the app icon with Core Graphics (used by the build script to make AppIcon.icns).
enum IconRenderer {
    static func image(size: Int) -> CGImage? {
        let s = CGFloat(size) / 1024
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: s, y: s)
        let space = CGColorSpaceCreateDeviceRGB()

        // Background squircle with a violet gradient.
        let bg = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
        ctx.saveGState()
        ctx.addPath(bg)
        ctx.clip()
        let colors = [CGColor(red: 0.35, green: 0.22, blue: 0.85, alpha: 1), CGColor(red: 0.12, green: 0.10, blue: 0.40, alpha: 1)] as CFArray
        if let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
        }
        ctx.restoreGState()

        // Handheld body.
        let body = CGRect(x: 170, y: 330, width: 684, height: 364)
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: CGColor(gray: 0, alpha: 0.45))
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: 150, cornerHeight: 150, transform: nil))
        ctx.setFillColor(CGColor(red: 0.90, green: 0.90, blue: 0.95, alpha: 1))
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        // Screen bezel and screen.
        ctx.addPath(CGPath(roundedRect: CGRect(x: 352, y: 392, width: 320, height: 240), cornerWidth: 26, cornerHeight: 26, transform: nil))
        ctx.setFillColor(CGColor(red: 0.20, green: 0.20, blue: 0.28, alpha: 1))
        ctx.fillPath()
        let screen = CGRect(x: 380, y: 418, width: 264, height: 188)
        ctx.saveGState()
        ctx.clip(to: screen)
        let screenColors = [CGColor(red: 0.45, green: 0.85, blue: 0.75, alpha: 1), CGColor(red: 0.20, green: 0.55, blue: 0.70, alpha: 1)] as CFArray
        if let g = CGGradient(colorsSpace: space, colors: screenColors, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 380, y: 606), end: CGPoint(x: 644, y: 418), options: [])
        }
        // A little pixel-art arrow on the screen.
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.9))
        let px: CGFloat = 22
        for (cx, cy) in [(0, 0), (1, 1), (2, 2), (1, 3), (0, 4), (1, 2), (0, 1), (0, 2), (0, 3)] {
            ctx.fill(CGRect(x: 480 + CGFloat(cx) * px, y: 456 + CGFloat(cy) * px, width: px, height: px))
        }
        ctx.restoreGState()

        // D-pad.
        ctx.setFillColor(CGColor(red: 0.22, green: 0.22, blue: 0.30, alpha: 1))
        ctx.fill(CGRect(x: 214, y: 488, width: 108, height: 36))
        ctx.fill(CGRect(x: 250, y: 452, width: 36, height: 108))

        // Face buttons.
        ctx.setFillColor(CGColor(red: 0.93, green: 0.30, blue: 0.50, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 760, y: 512, width: 56, height: 56))
        ctx.fillEllipse(in: CGRect(x: 704, y: 456, width: 56, height: 56))

        return ctx.makeImage()
    }

    static func writeIconset(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                guard let img = image(size: px) else { continue }
                let rep = NSBitmapImageRep(cgImage: img)
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name))
            }
        }
    }
}
