import AVFoundation
import AdvanceCore

/// Plays the emulator's 32768 Hz stereo stream through AVAudioEngine.
final class AudioOutput {
    let buffer = AudioRingBuffer(capacityFrames: 8192)
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?

    /// Holds the last sample so underruns fade to a constant instead of clicking.
    private final class Hold: @unchecked Sendable { var left: Float = 0; var right: Float = 0 }

    init() {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(APU.sampleRate), channels: 2) else { return }
        let ring = buffer
        let hold = Hold()
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList in
            let list = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard list.count >= 2, let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let count = Int(frameCount)
            let got = ring.pop(left: l, right: r, count: count)
            if got > 0 { hold.left = l[got - 1]; hold.right = r[got - 1] }
            for i in got..<count {
                hold.left *= 0.995; hold.right *= 0.995
                l[i] = hold.left; r[i] = hold.right
            }
            return noErr
        }
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        volume = Settings.volume
    }

    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    func start() {
        guard source != nil, !engine.isRunning else { return }
        do { try engine.start() } catch { NSLog("SwiftAdvance: audio failed to start: \(error)") }
    }

    func stop() { engine.pause() }
}
