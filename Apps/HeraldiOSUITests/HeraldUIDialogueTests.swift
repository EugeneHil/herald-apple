// HeraldUIDialogueTests: an end-to-end two-way dialogue through the running
// local server — the app under XCUITest on one side, a peer participant on
// the other. The peer is played between the app's own steps by
// Scripts/ui-peer.py (one short-lived session per step, over the server
// repository's audit.Client). The UI-test runner is an iOS process and
// cannot spawn host processes, so the orchestrator runs the tool as a step
// server on the host's loopback - which the simulator shares - and the test
// calls one URL per step.
//
// What the scenario proves, in order:
//   1. registration through the real onboarding, then the peer's chat;
//   2. app -> peer: a message typed in the composer reaches the peer;
//   3. peer -> app: the peer's messages appear in order, on the incoming side;
//   4. receipts: the peer's delivered/read acks flip the outgoing receipt
//      lines (F6: the line carries the receipt time);
//   5. a relaunch mid-dialogue keeps the sent and received history (F2).
// It deliberately does NOT assert the app's own acks back to the peer (the
// peer tool only records them) and covers no files (scenario d).
//
// Skips without the orchestrator (Scripts/ui-rehearsal.sh), like every
// scenario of this target.

import Foundation
import XCTest

@MainActor
final class HeraldUIDialogueTests: XCTestCase {
    private typealias Environment = HeraldUIHarness.Environment

    private enum Failure: Error {
        case peerStepFailed(String, status: Int, answer: String)
    }

    /// Everything the scenario derives from the run: the two parties, the
    /// per-run marker and the texts it sends.
    /// The last receipt lookup's geometry, for failure messages (the test
    /// runner's stdout does not reach the orchestrator's log).
    private var receiptDiagnostic = ""

    private struct Dialogue {
        let user: String
        let peer: String
        let marker: String
        let steps: URL

        var sentOne: String {
            "\(marker) a1"
        }

        var sentTwo: String {
            "\(marker) a2"
        }

        var peerOne: String {
            "\(marker) p1"
        }

        var peerTwo: String {
            "\(marker) p2"
        }

        var peerThree: String {
            "\(marker) p3"
        }

        var everything: [String] {
            [sentOne, peerOne, peerTwo, sentTwo, peerThree]
        }
    }

    // MARK: - The scenario

    func test_dialogue_two_way_with_receipts_and_relaunch() async throws {
        let (link, user) = try HeraldUIHarness.requireRegistrationEnvironment()
        let peer = try HeraldUIHarness.requirePeer()
        guard let marker = Environment.dialogueMarker, !marker.isEmpty,
              let steps = Environment.peerToolURL
        else {
            throw XCTSkip("no dialogue marker minted for this run - run Scripts/ui-rehearsal.sh")
        }
        let dialogue = Dialogue(user: user, peer: peer, marker: marker, steps: steps)

        // 1. Register and open the peer's conversation.
        let app = HeraldUIHarness.launchApp()
        HeraldUIHarness.registerAndReachChats(app, link: link, user: user)
        HeraldUIHarness.openConversation(app, peer: peer)

        // 2. App -> peer: the message typed here reaches the peer.
        let seqSentOne = try await sendAndConfirmDelivery(dialogue, text: dialogue.sentOne, from: app)
        XCTAssertTrue(waitFor("the first sent message shows on the outgoing side") {
            self.isBubble(dialogue.sentOne, outgoing: true, in: app)
        })
        assertReceipt(dialogue.sentOne, in: app, state: "Sent")

        // 3. Peer -> app: the peer answers twice while the chat is open.
        try await peerSends(dialogue, texts: [dialogue.peerOne, dialogue.peerTwo], firstIndex: 1)
        assertIncoming([dialogue.peerOne, dialogue.peerTwo], in: app)
        assertOrder([dialogue.sentOne, dialogue.peerOne, dialogue.peerTwo], in: app)
        XCTAssertNil(receiptLabel(dialogue.peerOne, in: app), "an incoming message carries no receipt line")
        XCTAssertNil(receiptLabel(dialogue.peerTwo, in: app), "an incoming message carries no receipt line")

        // 4. Receipts: delivered, then read - the labels follow the acks.
        try await peerAcks(dialogue, level: "delivered", uptoSeq: seqSentOne)
        assertReceipt(dialogue.sentOne, in: app, state: "Delivered")

        let seqSentTwo = try await sendAndConfirmDelivery(dialogue, text: dialogue.sentTwo, from: app)
        XCTAssertGreaterThan(seqSentTwo, seqSentOne, "the second message follows the first in the conversation")
        XCTAssertTrue(waitFor("the second sent message shows on the outgoing side") {
            self.isBubble(dialogue.sentTwo, outgoing: true, in: app)
        })
        assertReceipt(dialogue.sentTwo, in: app, state: "Sent")
        assertReceipt(dialogue.sentOne, in: app, state: "Delivered")

        try await peerAcks(dialogue, level: "read", uptoSeq: seqSentTwo)
        assertReceipt(dialogue.sentOne, in: app, state: "Read")
        assertReceipt(dialogue.sentTwo, in: app, state: "Read")
        let readLabels = [receiptLabel(dialogue.sentOne, in: app), receiptLabel(dialogue.sentTwo, in: app)]

        // The peer's last word lands after everything exchanged so far.
        try await peerSends(dialogue, texts: [dialogue.peerThree], firstIndex: 3)
        assertIncoming([dialogue.peerThree], in: app)
        assertOrder(dialogue.everything, in: app)
        XCTAssertNil(receiptLabel(dialogue.peerThree, in: app), "an incoming message carries no receipt line")

        // 5. Relaunch mid-dialogue: the history and the receipts survive.
        assertHistorySurvivesRelaunch(dialogue, receipts: readLabels)
    }

    // MARK: - The peer's turns

    /// Types the text in the composer, sends it, and waits until the peer
    /// received it intact from the app user; answers the message's seq.
    private func sendAndConfirmDelivery(_ dialogue: Dialogue, text: String, from app: XCUIApplication) async throws -> Int {
        sendFromApp(app, text: text)
        let delivered = try await runPeer(dialogue.steps, "await", ["contains": text])
        XCTAssertEqual(delivered["sender"] as? String, dialogue.user, "the peer received the message from the app user")
        XCTAssertEqual(delivered["text"] as? String, text, "the peer received the message intact")
        return try XCTUnwrap(delivered["seq"] as? Int, "the server assigned the message a seq")
    }

    private func peerSends(_ dialogue: Dialogue, texts: [String], firstIndex: Int) async throws {
        try await runPeer(dialogue.steps, "send", [
            "user": dialogue.peer, "to": dialogue.user, "marker": dialogue.marker,
            "messages": String(texts.count), "first-index": String(firstIndex)
        ])
    }

    private func peerAcks(_ dialogue: Dialogue, level: String, uptoSeq: Int) async throws {
        try await runPeer(dialogue.steps, "ack", [
            "user": dialogue.peer, "to": dialogue.user, "level": level, "upto-seq": String(uptoSeq)
        ])
    }

    /// One peer step on the step server the orchestrator runs
    /// (Scripts/ui-peer.py serve); its JSON answer. The URL carries message
    /// texts only - the peer's token stays in the tool's file on the host.
    @discardableResult
    private func runPeer(_ url: URL, _ command: String, _ query: [String: String]) async throws -> [String: Any] {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = url.port
        components.path = "/\(command)"
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, response) = try await URLSession.shared.data(from: XCTUnwrap(components.url))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let answer = String(data: data, encoding: .utf8) ?? ""
        let parsed = try? JSONSerialization.jsonObject(with: data)
        guard status == 200, let result = parsed as? [String: Any] else {
            throw Failure.peerStepFailed(command, status: status, answer: answer)
        }
        print("UI-TEST-PEER \(command) -> \(answer)")
        return result
    }

    // MARK: - Driving the app

    private func sendFromApp(_ app: XCUIApplication, text: String) {
        let composer = app.textFields["Message"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "the conversation shows the composer")
        composer.tap()
        composer.typeText(text)
        app.buttons["Send"].tap()
    }

    private func waitFor(_ message: String, timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            usleep(500_000)
        }
        HeraldUIHarness.attachConversationScreen(self, "dialogue-timeout")
        print("UI-TEST-TIMEOUT \(message)")
        return false
    }

    // MARK: - Reading the conversation

    /// The bubble showing exactly this text.
    private func bubble(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    /// A bubble on the outgoing side hugs the trailing edge, on the incoming
    /// side the leading one (ConversationView aligns the row by direction;
    /// the bubbles carry no direction in their accessibility elements).
    private func isBubble(_ text: String, outgoing: Bool, in app: XCUIApplication) -> Bool {
        let element = bubble(text, in: app)
        guard element.exists else { return false }
        let frame = element.frame
        let width = app.windows.firstMatch.frame.width
        return outgoing ? frame.maxX > width - 40 : frame.minX < 40
    }

    /// Waits until every text shows on the incoming side of the conversation.
    private func assertIncoming(_ texts: [String], in app: XCUIApplication) {
        XCTAssertTrue(waitFor("the peer's messages appear on the incoming side") {
            texts.allSatisfy { self.isBubble($0, outgoing: false, in: app) }
        })
    }

    /// The texts appear on screen in this order, top to bottom.
    private func assertOrder(_ texts: [String], in app: XCUIApplication) {
        var lastTop: CGFloat = -1
        for text in texts {
            let element = bubble(text, in: app)
            XCTAssertTrue(element.exists, "\(text) is in the conversation")
            XCTAssertGreaterThan(element.frame.minY, lastTop, "\(text) follows the previous message")
            lastTop = element.frame.minY
        }
    }

    /// Every receipt line of the conversation ("Sent hh:mm", "Delivered
    /// hh:mm", "Read hh:mm" - the label carries the receipt time, F6).
    private func receiptLabels(in app: XCUIApplication) -> XCUIElementQuery {
        app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Sent ' OR label BEGINSWITH 'Delivered ' OR label BEGINSWITH 'Read '")
        )
    }

    /// The receipt line under the bubble with this text: the trailing-aligned
    /// label directly below it (nearest first). A bubble without one (an incoming message)
    /// answers nil.
    private func receiptLabel(_ text: String, in app: XCUIApplication) -> String? {
        let frame = bubble(text, in: app).frame
        let labels = receiptLabels(in: app)
        var nearest: (element: XCUIElement, top: CGFloat)?
        var seen: [String] = []
        for index in 0 ..< labels.count {
            let element = labels.element(boundBy: index)
            let candidate = element.frame
            seen.append("\(element.label)@\(Int(candidate.minX)),\(Int(candidate.minY))-\(Int(candidate.maxX)),\(Int(candidate.maxY))")
            let belowBubble = candidate.minY >= frame.minY && candidate.minY - frame.maxY < 60
            // The line ends at the row's trailing edge, a little past the
            // bubble text's own (measured: 12 pt), and the row hugs that edge.
            let width = app.windows.firstMatch.frame.width
            let sameTrailingEdge = candidate.maxX >= frame.maxX - 8 && candidate.maxX > width - 40
            let nearer = nearest.map { candidate.minY < $0.top } ?? true
            if belowBubble, sameTrailingEdge, nearer {
                nearest = (element, candidate.minY)
            }
        }
        receiptDiagnostic = "\(text) bubble@\(Int(frame.minX)),\(Int(frame.minY))-\(Int(frame.maxX)),\(Int(frame.maxY)) labels=\(seen)"
        return nearest?.element.label
    }

    /// Waits for the bubble's receipt line to reach the state, then checks
    /// that it carries a time (F6).
    private func assertReceipt(_ text: String, in app: XCUIApplication, state: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(waitFor("\(text) shows \(state)") {
            self.receiptLabel(text, in: app)?.hasPrefix("\(state) ") == true
        }, "\(text) shows \(state) - \(receiptDiagnostic)", file: file, line: line)
        let label = receiptLabel(text, in: app)
        XCTAssertNotNil(
            label?.range(of: "^\(state) \\d{2}:\\d{2}$", options: .regularExpression),
            "\(text) receipt line '\(label ?? "nil")' carries the \(state) time",
            file: file, line: line
        )
    }

    /// Step 5: terminate, relaunch, reopen the conversation - the whole
    /// dialogue is still there, in order, with its receipt lines unchanged.
    private func assertHistorySurvivesRelaunch(_ dialogue: Dialogue, receipts: [String?]) {
        XCUIApplication().terminate()
        let relaunched = HeraldUIHarness.launchApp()
        HeraldUIHarness.openConversation(relaunched, peer: dialogue.peer)
        let everything = dialogue.everything
        XCTAssertTrue(waitFor("the dialogue history is visible after the relaunch") {
            everything.allSatisfy { self.bubble($0, in: relaunched).exists }
        }, "the sent and received history is intact after a relaunch (F2)")
        assertOrder(everything, in: relaunched)
        XCTAssertEqual(receiptLabel(dialogue.sentOne, in: relaunched), receipts[0], "the first receipt line is unchanged (F6)")
        XCTAssertEqual(receiptLabel(dialogue.sentTwo, in: relaunched), receipts[1], "the second receipt line is unchanged (F6)")
        XCTAssertNil(receiptLabel(dialogue.peerOne, in: relaunched), "an incoming message carries no receipt line after the relaunch")
    }
}
