import GloomyBoyCore
import AppKit
import MetalKit

/// Metal view that shows the GBA screen, aspect-correct, and forwards keys and dropped files.
final class GameView: MTKView, MTKViewDelegate {
    var session: EmulatorSession? {
        didSet {
            lastSequence = -1
            makeTexture(width: session?.frames.width ?? frameWidth, height: session?.frames.height ?? frameHeight)
        }
    }
    var input: InputController?
    var onOpenFile: ((URL) -> Void)?
    var smoothing = Settings.smoothing
    var integerScaling = Settings.integerScaling

    private var commandQueue: MTLCommandQueue!
    private var pipeline: MTLRenderPipelineState!
    private var texture: MTLTexture!
    private var nearest: MTLSamplerState!
    private var linear: MTLSamplerState!
    private var lastSequence = -1

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 position [[position]]; float2 uv; };
    vertex VOut vmain(uint vid [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
        float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
        float2 q = corners[vid];
        VOut o;
        o.position = float4(rect.x + q.x * rect.z, rect.y + q.y * rect.w, 0, 1);
        o.uv = float2(q.x, 1 - q.y);
        return o;
    }
    fragment float4 fmain(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
        return float4(tex.sample(s, in.uv).rgb, 1);
    }
    """

    init(frame: NSRect) {
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: frame, device: device)
        guard let device else { return }
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        preferredFramesPerSecond = 60
        delegate = self
        commandQueue = device.makeCommandQueue()

        do {
            let library = try device.makeLibrary(source: GameView.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "vmain")
            desc.fragmentFunction = library.makeFunction(name: "fmain")
            desc.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("GloomyBoy: Metal setup failed: \(error)")
        }

        makeTexture(width: 240, height: 160)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .nearest; sd.magFilter = .nearest
        nearest = device.makeSamplerState(descriptor: sd)
        sd.minFilter = .linear; sd.magFilter = .linear
        linear = device.makeSamplerState(descriptor: sd)

        registerForDraggedTypes([.fileURL])
    }

    required init(coder: NSCoder) { fatalError("not used") }

    /// The size of the picture on the texture; it follows the running game.
    private var frameWidth = 240, frameHeight = 160

    /// Makes a black texture of the game's size.
    private func makeTexture(width: Int, height: Int) {
        guard let device else { return }
        frameWidth = width
        frameHeight = height
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        td.usage = .shaderRead
        texture = device.makeTexture(descriptor: td)
        let black = [UInt32](repeating: 0xFF00_0000, count: width * height)
        black.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
    }

    // MARK: Drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        if let session {
            if session.frames.width != frameWidth || session.frames.height != frameHeight {
                makeTexture(width: session.frames.width, height: session.frames.height)
                lastSequence = -1
            }
            lastSequence = session.frames.read(since: lastSequence) { pixels in
                texture.replace(region: MTLRegionMake2D(0, 0, frameWidth, frameHeight), mipmapLevel: 0,
                                withBytes: pixels, bytesPerRow: frameWidth * 4)
            }
        }
        guard let pipeline, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let size = drawableSize
        var scale = min(size.width / CGFloat(frameWidth), size.height / CGFloat(frameHeight))
        if integerScaling && scale >= 1 { scale = floor(scale) }
        let w = CGFloat(frameWidth) * scale / size.width * 2
        let h = CGFloat(frameHeight) * scale / size.height * 2
        var rect = SIMD4<Float>(Float(-w / 2), Float(-h / 2), Float(w), Float(h))

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(smoothing ? linear : nearest, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        if event.isARepeat { return }
        if input?.key(event.keyCode, down: true) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if input?.key(event.keyCode, down: false) != true { super.keyUp(with: event) }
    }

    override func flagsChanged(with event: NSEvent) {
        let flag: NSEvent.ModifierFlags
        switch event.keyCode {
        case 56, 60: flag = .shift
        case 58, 61: flag = .option
        case 59, 62: flag = .control
        case 57: flag = .capsLock
        default: super.flagsChanged(with: event); return
        }
        input?.key(event.keyCode, down: event.modifierFlags.contains(flag))
    }

    // MARK: Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURL(sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = droppedURL(sender) else { return false }
        onOpenFile?(url)
        return true
    }

    private func droppedURL(_ sender: NSDraggingInfo) -> URL? {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.first
    }
}
