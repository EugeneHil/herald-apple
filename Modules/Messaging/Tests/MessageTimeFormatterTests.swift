// MessageTimeFormatter tests (post-v0.1 polish): a fixed clock, time zone
// and locale — today's message shows the local hour and minute, an older
// one a short date, the day boundary is the device's own, and a message
// moves with the zone and the day it is read in.

import Foundation
import Messaging
import XCTest

/// A value a test changes while the formatter keeps reading it.
private final class Setting<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Value

    init(_ initial: Value) {
        current = initial
    }

    func set(_ value: Value) {
        lock.withLock { current = value }
    }

    var read: @Sendable () -> Value {
        { [self] in lock.withLock { current } }
    }
}

final class MessageTimeFormatterTests: XCTestCase {
    private let utc = TimeZone.gmt
    private let moscow = TimeZone(identifier: "Europe/Moscow") ?? .current

    private func label(
        _ timestamp: String,
        now: String,
        zone: TimeZone = TimeZone.gmt
    ) -> String {
        MessageTimeFormatter(
            now: { Self.date(now) },
            timeZone: { zone },
            locale: Locale(identifier: "en_US")
        ).label(for: Self.millis(timestamp))
    }

    func test_a_message_from_today_shows_hour_and_minute() {
        XCTAssertEqual(label("2026-12-19T09:07:00Z", now: "2026-12-19T12:00:00Z"), "09:07")
    }

    func test_an_older_message_shows_a_short_date() {
        XCTAssertEqual(label("2026-12-18T23:59:00Z", now: "2026-12-19T00:01:00Z"), "Dec 18, 2026")
    }

    func test_the_day_boundary_is_the_devices_own() {
        // 21:05 UTC is five past midnight on the 19th at UTC+3.
        let now = "2026-12-18T21:05:00Z"
        XCTAssertEqual(
            label("2026-12-18T20:59:00Z", now: now, zone: moscow),
            "Dec 18, 2026",
            "23:59 on the 18th locally is an earlier day"
        )
        XCTAssertEqual(
            label("2026-12-18T21:01:00Z", now: now, zone: moscow),
            "00:01",
            "00:01 on the 19th locally is today"
        )
    }

    func test_a_message_moves_with_the_time_zone() {
        // 23:30 UTC on the 19th is 02:30 on the 20th at UTC+3: an earlier
        // day's message in one zone, one from today in the other.
        let now = "2026-12-20T00:10:00Z"
        XCTAssertEqual(label("2026-12-19T23:30:00Z", now: now), "Dec 19, 2026")
        XCTAssertEqual(label("2026-12-19T23:30:00Z", now: now, zone: moscow), "02:30")
    }

    func test_the_zone_is_read_at_every_label() {
        let zone = Setting(TimeZone.gmt)
        let ts = Self.millis("2026-12-19T23:30:00Z")
        let formatter = MessageTimeFormatter(
            now: { Self.date("2026-12-20T00:10:00Z") },
            timeZone: zone.read,
            locale: Locale(identifier: "en_US")
        )
        XCTAssertEqual(formatter.label(for: ts), "Dec 19, 2026")

        zone.set(moscow)

        XCTAssertEqual(formatter.label(for: ts), "02:30", "the device changed zone")
    }

    func test_the_clock_is_read_at_every_label() {
        let now = Setting(Self.date("2026-12-19T12:00:00Z"))
        let ts = Self.millis("2026-12-19T09:07:00Z")
        let formatter = MessageTimeFormatter(
            now: now.read,
            timeZone: { TimeZone.gmt },
            locale: Locale(identifier: "en_US")
        )
        XCTAssertEqual(formatter.label(for: ts), "09:07")

        now.set(Self.date("2026-12-20T12:00:00Z"))

        XCTAssertEqual(formatter.label(for: ts), "Dec 19, 2026", "a day later the same message shows its date")
    }

    private static func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso) ?? Date(timeIntervalSince1970: 0)
    }

    private static func millis(_ iso: String) -> Int64 {
        Int64(date(iso).timeIntervalSince1970 * 1000)
    }
}
