import Synchronization

/// Lock-free single-producer/single-consumer ring of stereo float frames.
/// The emulation thread pushes; the audio render callback pops.
public final class AudioRingBuffer: @unchecked Sendable {
    public let capacity: Int
    private let mask: Int
    private let samples: UnsafeMutablePointer<Float>
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)

    public init(capacityFrames: Int = 8192) {
        var c = 1
        while c < capacityFrames { c <<= 1 }
        capacity = c
        mask = c - 1
        samples = .allocate(capacity: c * 2)
        samples.initialize(repeating: 0, count: c * 2)
    }

    deinit { samples.deallocate() }

    /// Frames waiting to be played.
    public var available: Int {
        writeIndex.load(ordering: .acquiring) - readIndex.load(ordering: .acquiring)
    }

    @inline(__always)
    public func push(_ left: Float, _ right: Float) {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        guard w - r < capacity else { return }
        let i = (w & mask) * 2
        samples[i] = left
        samples[i + 1] = right
        writeIndex.store(w + 1, ordering: .releasing)
    }

    /// Copies up to `count` frames into the two channel buffers and returns how many were available.
    public func pop(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, count: Int) -> Int {
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        let n = min(count, w - r)
        for k in 0..<n {
            let i = ((r + k) & mask) * 2
            left[k] = samples[i]
            right[k] = samples[i + 1]
        }
        readIndex.store(r + n, ordering: .releasing)
        return n
    }

    /// Drops everything queued (consumer side).
    public func clear() {
        readIndex.store(writeIndex.load(ordering: .acquiring), ordering: .releasing)
    }
}
