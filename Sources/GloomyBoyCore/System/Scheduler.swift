/// Events the scheduler can fire. Each kind has one slot: scheduling it again replaces the old time.
public enum EventKind: Int, CaseIterable {
    case ppu = 0
    case timer0, timer1, timer2, timer3
    case apuSample
    case apuSequencer
}

/// Cycle-based event scheduler. `now` is the master clock in CPU cycles (16.78 MHz).
/// With only a handful of event kinds a linear scan beats a heap.
public final class Scheduler {
    public internal(set) var now: Int64 = 0
    /// Time of the earliest pending event.
    @usableFromInline var nextTime: Int64 = .max
    private var times: [Int64] = Array(repeating: .max, count: EventKind.allCases.count)

    init() {}

    func reset() {
        now = 0
        for i in 0..<times.count { times[i] = .max }
        nextTime = .max
    }

    @inline(__always)
    func schedule(_ kind: EventKind, at time: Int64) {
        times[kind.rawValue] = time
        if time < nextTime { nextTime = time } else { recompute() }
    }

    @inline(__always)
    func cancel(_ kind: EventKind) {
        times[kind.rawValue] = .max
        recompute()
    }

    func time(of kind: EventKind) -> Int64 { times[kind.rawValue] }

    private func recompute() {
        var m = Int64.max
        for t in times where t < m { m = t }
        nextTime = m
    }

    /// Removes and returns the earliest event due at or before `now`, with its scheduled time.
    @inline(__always)
    func popDue() -> (EventKind, Int64)? {
        guard nextTime <= now else { return nil }
        var best = 0
        var bestTime = Int64.max
        for i in 0..<times.count where times[i] < bestTime {
            bestTime = times[i]; best = i
        }
        times[best] = .max
        recompute()
        return (EventKind(rawValue: best)!, bestTime)
    }

    @inline(__always)
    func advance(_ cycles: Int) { now &+= Int64(cycles) }

    func skipToNextEvent() { if nextTime != .max && nextTime > now { now = nextTime } }

    // MARK: Save state
    func save(_ w: StateWriter) {
        w.write(now)
        for t in times { w.write(t) }
    }

    func load(_ r: StateReader) throws {
        now = try r.read()
        for i in 0..<times.count { times[i] = try r.read() }
        recompute()
    }
}
