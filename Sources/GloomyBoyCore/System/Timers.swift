/// The four 16-bit timers. Free-running timers are computed lazily from the clock and
/// only wake the scheduler on overflow; cascade timers count overflows of the previous one.
final class Timers {
    unowned(unsafe) let scheduler: Scheduler
    unowned(unsafe) let irq: InterruptController
    unowned(unsafe) var apu: APU!
    unowned(unsafe) let bus: Bus

    private var reload = [UInt16](repeating: 0, count: 4)
    private var control = [UInt16](repeating: 0, count: 4)
    private var counter = [UInt32](repeating: 0, count: 4)
    private var startTime = [Int64](repeating: 0, count: 4)
    private static let shifts: [Int64] = [0, 6, 8, 10]
    private static let events: [EventKind] = [.timer0, .timer1, .timer2, .timer3]
    private static let irqs: [Interrupt] = [.timer0, .timer1, .timer2, .timer3]

    init(scheduler: Scheduler, irq: InterruptController, bus: Bus) {
        self.scheduler = scheduler
        self.irq = irq
        self.bus = bus
    }

    @inline(__always) private func running(_ i: Int) -> Bool { control[i] & 0x80 != 0 }
    @inline(__always) private func cascade(_ i: Int) -> Bool { i > 0 && control[i] & 0x04 != 0 }
    @inline(__always) private func shift(_ i: Int) -> Int64 { Timers.shifts[Int(control[i] & 3)] }

    private func currentCounter(_ i: Int) -> UInt16 {
        guard running(i) && !cascade(i) else { return UInt16(truncatingIfNeeded: counter[i]) }
        let elapsed = (scheduler.now - startTime[i]) >> shift(i)
        let value = Int64(counter[i]) + max(0, elapsed)
        return UInt16(min(value, 0xFFFF))
    }

    func read16(_ o: Int) -> UInt16 {
        let i = (o - 0x100) >> 2
        return o & 2 == 0 ? currentCounter(i) : control[i]
    }

    func write16(_ o: Int, _ v: UInt16) {
        let i = (o - 0x100) >> 2
        if o & 2 == 0 {
            reload[i] = v
            bus.setIO16(o, v)
        } else {
            setControl(i, v & 0x00C7)
            bus.setIO16(o, control[i])
        }
    }

    private func setControl(_ i: Int, _ v: UInt16) {
        let wasRunning = running(i)
        if wasRunning && !cascade(i) { counter[i] = UInt32(currentCounter(i)) }
        control[i] = v
        if !wasRunning && running(i) { counter[i] = UInt32(reload[i]) }
        startTime[i] = scheduler.now
        reschedule(i)
    }

    private func reschedule(_ i: Int) {
        if running(i) && !cascade(i) {
            let ticks = Int64(0x10000 - counter[i])
            scheduler.schedule(Timers.events[i], at: startTime[i] + (ticks << shift(i)))
        } else {
            scheduler.cancel(Timers.events[i])
        }
    }

    /// Scheduler callback: timer `i` overflowed at `time`.
    func overflowEvent(_ i: Int, at time: Int64) {
        counter[i] = UInt32(reload[i])
        startTime[i] = time
        reschedule(i)
        overflowed(i)
    }

    private func overflowed(_ i: Int) {
        if control[i] & 0x40 != 0 { irq.request(Timers.irqs[i]) }
        if i < 2 { apu.timerOverflow(i) }
        let next = i + 1
        if next < 4 && running(next) && cascade(next) {
            counter[next] += 1
            if counter[next] > 0xFFFF {
                counter[next] = UInt32(reload[next])
                overflowed(next)
            }
        }
    }

    func reset() {
        for i in 0..<4 {
            reload[i] = 0; control[i] = 0; counter[i] = 0; startTime[i] = 0
            scheduler.cancel(Timers.events[i])
        }
    }

    func save(_ w: StateWriter) {
        for i in 0..<4 { w.write(reload[i]); w.write(control[i]); w.write(counter[i]); w.write(startTime[i]) }
    }

    func load(_ r: StateReader) throws {
        for i in 0..<4 {
            reload[i] = try r.read(); control[i] = try r.read(); counter[i] = try r.read(); startTime[i] = try r.read()
        }
    }
}
