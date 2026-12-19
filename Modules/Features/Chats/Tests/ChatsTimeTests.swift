// Chats list times (post-v0.1 polish): a row shows the device's local
// time — a message from today its hour and minute in the local zone, an
// older one its short date; a missed call follows the same rule.

@testable import Chats
import Foundation
import Messaging
import XCTest

extension Fixtures {
    /// The clock every scenario reads by default: UTC on the epoch's first
    /// day, so the fixture timestamps (3_600_000 ms and its multiples) are
    /// messages from today.
    static let fixedTime = MessageTimeFormatter(
        now: { Date(timeIntervalSince1970: 0) },
        timeZone: { TimeZone.gmt },
        locale: Locale(identifier: "en_US")
    )
}

@MainActor
final class ChatsTimeTests: XCTestCase {
    private let alice = "alice"
    private let bob = "bob"

    /// A device at UTC+3, read at 00:10 UTC on the 20th (03:10 there).
    private var device: MessageTimeFormatter {
        MessageTimeFormatter(
            now: { utc("2026-12-20T00:10:00Z") },
            timeZone: { TimeZone(identifier: "Europe/Moscow") ?? .current },
            locale: Locale(identifier: "en_US")
        )
    }

    private func makeViewModel(store: MessageStore, missed: EventSource<MissedCallEvent>) -> ChatsViewModel {
        ChatsViewModel(
            localUser: alice,
            store: store,
            events: Fixtures.messagingEvents().subscribe,
            missedCalls: missed.subscribe,
            users: UserSearchingFake(),
            time: device
        )
    }

    func test_a_message_from_today_shows_the_local_hour_and_minute() async throws {
        let store = try Fixtures.inMemoryStore()
        // 23:30 UTC on the 19th is 02:30 on the 20th at UTC+3.
        _ = await store.append(Fixtures.message(
            id: "m1", conversation: ConversationKey.key(alice, bob), from: bob, to: alice,
            seq: 1, text: "Still up?", ts: millis("2026-12-19T23:30:00Z")
        ))
        let viewModel = makeViewModel(store: store, missed: Fixtures.missedCallEvents())

        await viewModel.refresh()

        XCTAssertEqual(viewModel.rows.first?.timestamp, "02:30", "today's message: the local hour and minute")
    }

    func test_an_older_message_shows_its_short_date() async throws {
        let store = try Fixtures.inMemoryStore()
        // 12:00 UTC on the 19th is 15:00 there: an earlier day than now.
        _ = await store.append(Fixtures.message(
            id: "m1", conversation: ConversationKey.key(alice, bob), from: bob, to: alice,
            seq: 1, text: "See you tomorrow", ts: millis("2026-12-19T12:00:00Z")
        ))
        let viewModel = makeViewModel(store: store, missed: Fixtures.missedCallEvents())

        await viewModel.refresh()

        XCTAssertEqual(viewModel.rows.first?.timestamp, "Dec 19, 2026", "an older message: its short date")
    }

    func test_a_missed_call_shows_the_local_time_too() async throws {
        let store = try Fixtures.inMemoryStore()
        let missed = Fixtures.missedCallEvents()
        let viewModel = makeViewModel(store: store, missed: missed)

        viewModel.start()
        missed.yield(MissedCallEvent(peer: bob, ts: millis("2026-12-19T23:30:00Z")))
        missed.finish()

        let appeared = await waitFor(!viewModel.rows.isEmpty)
        XCTAssertTrue(appeared, "the missed call shows its row")
        XCTAssertEqual(viewModel.rows.first?.timestamp, "02:30", "the missed call's local time")
        viewModel.stop()
    }
}

private func utc(_ iso: String) -> Date {
    ISO8601DateFormatter().date(from: iso) ?? Date(timeIntervalSince1970: 0)
}

private func millis(_ iso: String) -> Int64 {
    Int64(utc(iso).timeIntervalSince1970 * 1000)
}
