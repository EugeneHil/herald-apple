// HeraldUIRehearsalTests (the 2026-12-26 idle run, item 9): the iOS half of
// e2e-checklist items 1, 2 and 7 against a local server, driven through the
// real onboarding UI. Additive only — no product-code change; if the harness
// needed a hook inside the app, the run would have stopped (it does not: the
// invite link typed into the real onboarding carries host, port, pin and
// code). Every test SKIPS unless the orchestrator (Scripts/ui-rehearsal.sh)
// minted an invite for this run and passed it through the test-runner
// environment, so a plain CI run of the target stays green without a server:
//   HERALD_INVITE_LINK  the herald://join link minted for the app user
//   HERALD_USERNAME     the app user's name (the invite's user)
//   HERALD_PEER         the peer user's name (the second party)
// The peer side (messages sent while the app is not running) is played by
// the server repository's acceptance tooling (scripts/acceptance/peer-drive.py
// over audit.Client), driven by the orchestrator between xcodebuild calls.

import XCTest

@MainActor
final class HeraldUIRehearsalTests: XCTestCase {
    typealias Environment = HeraldUIHarness.Environment

    private var backlogMarker: String {
        Environment.backlogMarker
    }

    private func launchApp() -> XCUIApplication {
        HeraldUIHarness.launchApp()
    }

    private func registerAndReachChats(_ app: XCUIApplication, link: String, user: String) {
        HeraldUIHarness.registerAndReachChats(app, link: link, user: user)
    }

    private func openConversation(_ app: XCUIApplication, peer: String) {
        HeraldUIHarness.openConversation(app, peer: peer)
    }

    private func backlogBubbleCount(_ app: XCUIApplication, marker: String) -> Int {
        let bubbles = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", marker)
        )
        return bubbles.count
    }

    /// The conversation screen as the test saw it, for a post-mortem.
    private func attachConversationScreen(_ name: String) {
        HeraldUIHarness.attachConversationScreen(self, name)
    }

    /// Item 1 (iOS row): register through an invite link, reach the chats.
    func test_register_through_invite_reaches_chats() throws {
        let (link, user) = try HeraldUIHarness.requireRegistrationEnvironment()
        let app = launchApp()
        registerAndReachChats(app, link: link, user: user)
    }

    /// Item 2 (iOS row, F1 regression): the peer sent several messages while
    /// the app was not running; launching the app and opening the
    /// conversation shows every one of them.
    func test_backlog_sent_while_closed_is_visible_after_launch() throws {
        let peer = try HeraldUIHarness.requirePeer()
        let marker = backlogMarker
        let app = launchApp()

        openConversation(app, peer: peer)
        let deadline = Date().addingTimeInterval(20)
        var count = 0
        while Date() < deadline {
            count = backlogBubbleCount(app, marker: marker)
            if count >= 3 {
                break
            }
            usleep(500_000)
        }
        if count < 3 {
            attachConversationScreen("backlog-not-visible")
        }
        XCTAssertGreaterThanOrEqual(
            count, 3,
            "every backlog message the peer sent while the app is closed is visible (F1)"
        )
    }

    /// Item 2's F2 regression: after another relaunch the history is still
    /// there — the store is on disk now.
    func test_history_survives_relaunch() throws {
        let peer = try HeraldUIHarness.requirePeer()
        let marker = backlogMarker
        let app = launchApp()

        openConversation(app, peer: peer)
        let deadline = Date().addingTimeInterval(20)
        var count = 0
        while Date() < deadline {
            count = backlogBubbleCount(app, marker: marker)
            if count >= 1 {
                break
            }
            usleep(500_000)
        }
        if count < 1 {
            attachConversationScreen("history-not-visible")
        }
        XCTAssertGreaterThanOrEqual(
            count, 1,
            "the conversation history is still visible after a relaunch (F2)"
        )
    }
}
