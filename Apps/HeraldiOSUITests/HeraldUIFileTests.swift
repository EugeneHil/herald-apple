// HeraldUIFileTests: scenario d of the rehearsal checklist - a file both
// ways between the app under XCUITest and a peer participant, through the
// running local server (no call is up, so "Attach file" takes the server
// transport on both sides). The peer is played between the app's own steps
// by Scripts/ui-peer.py (send-file / await-file) on the step server the
// orchestrator runs on the host's loopback - the UI-test runner is an iOS
// process and cannot spawn host processes.
//
// What the scenario proves, in order:
//   1. registration through the real onboarding, then the peer's chat;
//   2. peer -> app: the peer's file message shows on the incoming side with
//      its name, size and transport label; a tap fetches it (the app checks
//      the server's digest - a mismatch surfaces as an error instead) and
//      the preview shows the file's text;
//   3. app -> peer: the file the orchestrator placed in the simulator's own
//      Files storage ("On My iPhone") is picked in the system document
//      picker behind "Attach file"; the outgoing entry turns into a file
//      message in the history, and the peer - fetching what the app
//      uploaded - gets exactly the picked bytes (size and SHA-256);
//   4. the receipt line under the sent file follows the peer's ack;
//   5. a relaunch keeps both file messages.
// Not covered: the data-channel transport (needs a call), the "Send via
// server" fallback after a failed data-channel send, over-quota and
// digest-mismatch errors, the mid-transfer progress bar (a 2 KB upload on
// the loopback finishes between two UI snapshots).
//
// Skips without the orchestrator (Scripts/ui-rehearsal.sh), like every
// scenario of this target.

import Foundation
import XCTest

@MainActor
final class HeraldUIFileTests: XCTestCase {
    private typealias Environment = HeraldUIHarness.Environment

    private enum Failure: Error {
        case peerStepFailed(String, status: Int, answer: String)
    }

    /// Everything the scenario derives from the run: the two parties, the
    /// per-run marker, the file the app picks and where the peer's steps run.
    private struct Scenario {
        let link: String
        let user: String
        let peer: String
        let marker: String
        let pickedName: String
        let pickedSHA256: String
        let steps: URL

        /// The file the peer sends: 4 KiB, its name carries the marker.
        var peerName: String {
            "\(marker)-peer.txt"
        }

        /// Both files open with the same line (the orchestrator and the peer
        /// tool fill them the same way from the marker).
        var firstLine: String {
            "Herald UI rehearsal file \(marker)"
        }

        /// The document picker names a file's cell "<name without extension>, <extension>".
        var pickedCell: String {
            let stem = pickedName.split(separator: ".").dropLast().joined(separator: ".")
            return "\(stem), txt"
        }
    }

    /// The last screen lookup's findings, for failure messages (the test
    /// runner's stdout does not reach the orchestrator's log).
    private var diagnostic = ""

    // MARK: - The scenario

    func test_file_both_ways_through_the_server() async throws {
        let scenario = try makeScenario()
        let app = HeraldUIHarness.launchApp()
        HeraldUIHarness.registerAndReachChats(app, link: scenario.link, user: scenario.user)
        HeraldUIHarness.openConversation(app, peer: scenario.peer)

        // 2. Peer -> app: the file message, then the fetched preview.
        _ = try await peerSendsFile(scenario)
        assertFileBubble(scenario.peerName, size: "4 KB", outgoing: false, in: app)
        app.buttons["Open \(scenario.peerName)"].tap()
        assertPreviewShows(scenario.firstLine, in: app, what: "the peer's file")
        app.buttons["close"].tap()

        // 3. App -> peer: pick the placed file; the entry becomes a message.
        try await pickInDocumentPicker(scenario.pickedCell, in: app)
        assertFileBubble(scenario.pickedName, size: "2 KB", outgoing: true, in: app)
        XCTAssertFalse(app.staticTexts["Not sent"].exists, "the send did not fail")
        try await peerReceivedFile(scenario)

        // 4. The receipt line under the sent file follows the peer's ack.
        assertReceipt(scenario.pickedName, state: "Delivered", in: app)

        // 5. Relaunch: both file messages are still there.
        XCUIApplication().terminate()
        let relaunched = HeraldUIHarness.launchApp()
        HeraldUIHarness.openConversation(relaunched, peer: scenario.peer)
        assertFileBubble(scenario.peerName, size: "4 KB", outgoing: false, in: relaunched)
        assertFileBubble(scenario.pickedName, size: "2 KB", outgoing: true, in: relaunched)
    }

    // MARK: - The peer's turns

    /// The peer uploads a file and records it as a file message.
    private func peerSendsFile(_ scenario: Scenario) async throws -> [String: Any] {
        try await runPeer(scenario.steps, "send-file", [
            "user": scenario.peer, "to": scenario.user, "marker": scenario.marker,
            "name": scenario.peerName, "size": "4096"
        ])
    }

    /// The peer waits for the app's file message, fetches what the app
    /// uploaded and checks it against the picked file's digest; then acks
    /// it delivered. Answers the tool's findings for the assertions.
    @discardableResult
    private func peerReceivedFile(_ scenario: Scenario) async throws -> [String: Any] {
        let reached = try await runPeer(scenario.steps, "await-file", [
            "user": scenario.peer, "to": scenario.user,
            "contains": scenario.pickedName, "sha256": scenario.pickedSHA256, "ack": "delivered"
        ])
        XCTAssertEqual(reached["sender"] as? String, scenario.user, "the peer got the file message from the app user")
        XCTAssertEqual(reached["name"] as? String, scenario.pickedName, "the file kept its name")
        XCTAssertEqual(reached["transport"] as? String, "server", "the file traveled through the server")
        XCTAssertEqual(reached["fetchedBytes"] as? Int, 2048, "the peer fetched the picked file's size")
        XCTAssertEqual(reached["fetchedSha256"] as? String, scenario.pickedSHA256, "the peer fetched the picked bytes")
        XCTAssertEqual(reached["headerSha256"] as? String, scenario.pickedSHA256, "the server's digest is the picked file's")
        XCTAssertEqual(reached["verified"] as? Bool, true, "the peer tool's own check - \(reached)")
        return reached
    }

    /// One peer step on the step server the orchestrator runs
    /// (Scripts/ui-peer.py serve); its JSON answer. The URL carries names
    /// and digests only - the peer's token stays in the tool's file on the host.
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
        return result
    }

    // MARK: - Driving the app

    /// Opens the document picker behind "Attach file" and taps the file's
    /// cell. The picker opens on its last used tab, so "Browse" (the tab
    /// bar's third button, where the device's own storage lives) is tapped
    /// only while the cell is not on screen.
    private func pickInDocumentPicker(_ cell: String, in app: XCUIApplication) async throws {
        app.buttons["Attach file"].tap()
        let target = app.cells.matching(NSPredicate(format: "identifier == %@", cell)).firstMatch
        let tabs = app.tabBars["DOC.browsingModeTabBar"]
        XCTAssertTrue(waitFor("the document picker opens") { tabs.exists }, "the document picker opens - \(diagnostic)")
        if !target.exists {
            tabs.buttons.element(boundBy: 2).tap()
        }
        XCTAssertTrue(waitFor("the placed file shows in the picker") { target.exists }, "the placed file shows in the picker - \(diagnostic)")
        target.tap()
    }

    private func waitFor(_ message: String, timeout: TimeInterval = 30, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            usleep(500_000)
        }
        diagnostic = "timed out: \(message); screen: \(appSummary())"
        return false
    }

    /// The labelled lines of the app's element tree, enough to see which
    /// bubbles, labels and receipts were on screen when a lookup timed out.
    private func appSummary() -> String {
        let lines = XCUIApplication().debugDescription.split(separator: "\n").filter { line in
            let text = String(line)
            return text.contains("label:") && !text.contains("scroll bar")
        }
        return lines.prefix(60).map(String.init).joined(separator: "\n")
    }

    // MARK: - Reading the conversation

    /// The "Open <name>" button of the file message, if it is on screen.
    private func fileBubble(_ name: String, in app: XCUIApplication) -> XCUIElement? {
        let button = app.buttons["Open \(name)"]
        return button.exists ? button : nil
    }

    /// The file message sits on the given side and carries the server
    /// transport label with its size.
    private func assertFileBubble(_ name: String, size: String, outgoing: Bool, in app: XCUIApplication) {
        XCTAssertTrue(waitFor("\(name) is in the conversation") { self.fileBubble(name, in: app) != nil },
                      "\(name) is in the conversation - \(diagnostic)")
        let frame = fileBubble(name, in: app)?.frame ?? .zero
        let width = app.windows.firstMatch.frame.width
        XCTAssertTrue(outgoing ? frame.maxX > width - 40 : frame.minX < 40,
                      "\(name) sits on the \(outgoing ? "outgoing" : "incoming") side (frame \(frame))")
        XCTAssertTrue(app.staticTexts["via server · \(size)"].exists,
                      "\(name) carries the server transport label and its size")
        XCTAssertFalse(app.staticTexts["The file could not be fetched"].exists, "no fetch error is shown")
    }

    /// The Quick Look preview is up and shows the file's first line.
    private func assertPreviewShows(_ firstLine: String, in app: XCUIApplication, what: String) {
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", firstLine)).firstMatch
        XCTAssertTrue(waitFor("\(what) opens in the preview") { text.exists },
                      "\(what) opens in the preview - \(diagnostic)")
        XCTAssertTrue(app.otherElements["QLPreviewControllerView"].exists, "the preview is Quick Look's")
    }

    /// Waits for the file message's receipt line to reach the state; the
    /// line is the status text nearest under the bubble.
    private func assertReceipt(_ name: String, state: String, in app: XCUIApplication) {
        XCTAssertTrue(waitFor("\(name) shows \(state)") { self.receiptLabel(name, in: app)?.hasPrefix("\(state) ") == true },
                      "\(name) shows \(state) - \(diagnostic)")
        XCTAssertNotNil(receiptLabel(name, in: app)?.range(of: "^\(state) \\d{2}:\\d{2}$", options: .regularExpression),
                        "the receipt line carries the \(state) time (F6)")
    }

    /// The receipt line under the file bubble with this name: the status
    /// text nearest under it ("Sent hh:mm", "Delivered hh:mm", "Read hh:mm").
    private func receiptLabel(_ name: String, in app: XCUIApplication) -> String? {
        let bubble = app.buttons["Open \(name)"]
        guard bubble.exists else { return nil }
        let frame = bubble.frame
        let labels = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Sent ' OR label BEGINSWITH 'Delivered ' OR label BEGINSWITH 'Read '")
        )
        var nearest: String?
        var top = CGFloat.greatestFiniteMagnitude
        for index in 0 ..< labels.count {
            let element = labels.element(boundBy: index)
            let candidate = element.frame
            let under = candidate.minY >= frame.minY && candidate.minY - frame.maxY < 60
            if under, candidate.minY < top {
                nearest = element.label
                top = candidate.minY
            }
        }
        return nearest
    }

    // MARK: - The run environment

    private func makeScenario() throws -> Scenario {
        let (link, user) = try HeraldUIHarness.requireRegistrationEnvironment()
        let peer = try HeraldUIHarness.requirePeer()
        let process = ProcessInfo.processInfo.environment
        guard let marker = process["HERALD_FILE_MARKER"], !marker.isEmpty,
              let name = process["HERALD_FILE_NAME"], !name.isEmpty,
              let digest = process["HERALD_FILE_SHA256"], !digest.isEmpty,
              let steps = Environment.peerToolURL
        else {
            throw XCTSkip("no file scenario minted for this run - run Scripts/ui-rehearsal.sh")
        }
        return Scenario(link: link, user: user, peer: peer, marker: marker, pickedName: name, pickedSHA256: digest, steps: steps)
    }
}
