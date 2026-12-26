// ConversationReceiptTimeTests (F6, 2026-12-22 rehearsal): the receipt
// line under an outgoing bubble carries the receipt time (spec 4.7), not
// the message's own — "Read 23:28" was shown for a message sent at 23:28
// and read at 23:37.

@testable import Conversation
import CoreBridge
import Messaging
import XCTest

@MainActor
final class ConversationReceiptTimeTests: XCTestCase {
    private let alice = "alice"
    private let bob = "bob"

    func test_receipt_label_shows_the_receipt_time_not_the_message_time() async throws {
        // F6 (2026-12-22 rehearsal): the file was sent 23:28 and read at
        // 23:37 — the Mac showed "Read 23:28". The receipt line carries
        // the receipt time (spec 4.7), here the read ack's processing
        // time on the injected clock.
        let store = try Fixtures.inMemoryStore()
        let conversation = ConversationKey.key(alice, bob)
        _ = await store.append(Fixtures.message(
            id: "m1", conversation: conversation, from: alice, to: bob,
            seq: 1, ts: 3_600_000
        ))
        let service = MessagingService(
            localUser: alice,
            store: store,
            outbox: Outbox(),
            signaling: SignalingSendingFake(),
            nowMs: { 9_000_000 }
        )
        let ack = HRLEnvelope(
            v: 1,
            type: HRLTypes.msgAckRead,
            id: "env-ack-read",
            ts: 1000,
            bodyJSON: HRLMsgAck(conversation: conversation, uptoSeq: 1).bodyJSON
        )
        await service.handle(.envelope(ack))

        let context = Scenario.context(store: store, localUser: alice, peer: bob)
        await context.viewModel.refresh()

        XCTAssertEqual(
            context.viewModel.rows.first?.receipt?.label, "Read 02:30",
            "the receipt line shows the receipt time, not the message time"
        )
    }
}
