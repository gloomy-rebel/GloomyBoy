import Foundation
import XCTest
@testable import GloomyBoyCore

/// Drives the cartridge clock the way games do: bit-banging GPIO pins through the bus.
final class RTCTests: XCTestCase {
    private var gba: GBA!
    private var rtc: RTC!
    private let date: Date = {
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 5; c.hour = 14; c.minute = 7; c.second = 9
        return Calendar.current.date(from: c)!
    }()

    override func setUpWithError() throws {
        // The marker string is how carts with a clock are recognised.
        var rom = [UInt8](repeating: 0, count: 0x200)
        rom += Array("SIIRTC_V001".utf8)
        let cart = try Cartridge(data: rom)
        gba = try GBA(cartridge: cart)
        rtc = try XCTUnwrap(cart.gpio?.rtc)
        rtc.clock = { [date] in date }
    }

    private func pins(_ v: UInt16) { gba.bus.store16(0x0800_00C4, v) }
    private func direction(_ v: UInt16) { gba.bus.store16(0x0800_00C6, v) }

    private func send(_ byte: UInt8, msbFirst: Bool) {
        for i in 0..<8 {
            let bit = UInt16(msbFirst ? byte >> (7 - i) & 1 : byte >> i & 1)
            pins(bit << 1 | 4)      // SCK low, CS high
            pins(bit << 1 | 5)      // SCK rising edge latches SIO
        }
    }

    private func receive(_ count: Int) -> [UInt8] {
        (0..<count).map { _ in
            var v: UInt8 = 0
            for i in 0..<8 {
                pins(4); pins(5)
                v |= UInt8((gba.bus.load16(0x0800_00C4) >> 1) & 1) << i
            }
            return v
        }
    }

    private func transfer(command: UInt8, write data: [UInt8] = [], read count: Int = 0) -> [UInt8] {
        gba.bus.store16(0x0800_00C8, 1)  // registers readable
        direction(7)
        pins(1); pins(5)                 // CS rises with SCK high
        send(command, msbFirst: true)
        for b in data { send(b, msbFirst: false) }
        direction(5)                     // SIO becomes an input
        let result = receive(count)
        pins(1)                          // CS low ends the transfer
        return result
    }

    func testDetectedOnlyWithMarker() throws {
        XCTAssertNil(try Cartridge(data: [UInt8](repeating: 0, count: 0x400)).gpio)
    }

    func testReadsDateTimeInBCD() {
        // 2026-12-05 was a Saturday (6); the hour carries the PM flag.
        XCTAssertEqual(transfer(command: 0x65, read: 7), [0x26, 0x12, 0x05, 0x06, 0x94, 0x07, 0x09])
        XCTAssertEqual(transfer(command: 0x67, read: 3), [0x94, 0x07, 0x09])
    }

    func testStatusAndTwelveHourMode() {
        XCTAssertEqual(transfer(command: 0x63, read: 1), [RTC.mode24h])
        _ = transfer(command: 0x62, write: [0x00])
        XCTAssertEqual(transfer(command: 0x63, read: 1), [0x00])
        XCTAssertEqual(transfer(command: 0x67, read: 3), [0x82, 0x07, 0x09], "2 PM in 12-hour mode")
    }

    func testWritingTheTimeSetsAnOffset() {
        _ = transfer(command: 0x64, write: [0x27, 0x01, 0x02, 0x05, 0x08, 0x30, 0x00])
        XCTAssertEqual(transfer(command: 0x65, read: 7), [0x27, 0x01, 0x02, 0x06, 0x08, 0x30, 0x00],
                       "weekday is derived from the date")
        let restored = RTC()
        restored.loadPersistentData(rtc.persistentData)
        XCTAssertEqual(restored.offset, rtc.offset)
        XCTAssertEqual(restored.status, rtc.status)
    }

    func testROMReadsBackWhenPortIsWriteOnly() {
        _ = transfer(command: 0x65, read: 7)
        gba.bus.store16(0x0800_00C8, 0)
        XCTAssertEqual(gba.bus.load16(0x0800_00C4), 0, "original ROM bytes")
    }

    func testStateRoundTrip() throws {
        _ = transfer(command: 0x62, write: [0x00])
        let state = gba.saveState()
        _ = transfer(command: 0x62, write: [0x40])
        try gba.loadState(state)
        XCTAssertEqual(rtc.status, 0)
    }
}
