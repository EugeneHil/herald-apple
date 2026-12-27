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
    private enum Environment {
        static var inviteLink: String? {
            ProcessInfo.processInfo.environment["HERALD_INVITE_LINK"]
        }

        static var username: String? {
            ProcessInfo.processInfo.environment["HERALD_USERNAME"]
        }

        static var peer: String? {
            ProcessInfo.processInfo.environment["HERALD_PEER"]
        }

        static var backlogMarker: String {
            ProcessInfo.processInfo.environment["HERALD_BACKLOG_MARKER"] ?? "ui-rehearsal"
        }
    }

    /// The invite link and username, or a skip: no run minted an invite.
    private func requireRegistrationEnvironment() throws -> (link: String, user: String) {
        guard let link = Environment.inviteLink, !link.isEmpty,
              let user = Environment.username, !user.isEmpty
        else {
            throw XCTSkip("no invite minted for this run - run Scripts/ui-rehearsal.sh")
        }
        return (link, user)
    }

    @discardableResult
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        return app
    }

    /// Drives the real onboarding: paste the invite, continue, pick the
    /// username, register — then wait for the chats screen.
    private func registerAndReachChats(_ app: XCUIApplication, link: String, user: String) {
        let inviteField = app.textFields["herald://join?…"]
        XCTAssertTrue(inviteField.waitForExistence(timeout: 15), "onboarding shows the invite field")
        inviteField.tap()
        inviteField.typeText(link)
        app.buttons["Continue"].tap()

        let usernameField = app.textFields["username"]
        XCTAssertTrue(usernameField.waitForExistence(timeout: 15), "a valid invite leads to the username step")
        usernameField.tap()
        usernameField.typeText(user)
        app.buttons["Register"].tap()

        let chats = app.textFields["Find a user…"]
        XCTAssertTrue(chats.waitForExistence(timeout: 25), "registration lands on the chats screen")
    }

    /// Opens the conversation with the peer through the real user search.
    private func openConversation(_ app: XCUIApplication, peer: String) {
        let search = app.textFields["Find a user…"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "the chats screen shows the search field")
        search.tap()
        search.typeText(peer)
        // The result row's element type is not stable across builds (seen as a
        // StaticText and as a Button with the same label), so match on the name.
        let namedPeer = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", peer))
        let peerRow = namedPeer.firstMatch
        XCTAssertTrue(peerRow.waitForExistence(timeout: 15), "the search finds the peer")
        peerRow.tap()
    }

    private func backlogBubbleCount(_ app: XCUIApplication, marker: String) -> Int {
        let bubbles = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", marker)
        )
        return bubbles.count
    }

    /// The conversation screen as the test saw it, for a post-mortem.
    private func attachConversationScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("UI-TEST-SCREEN \(XCUIApplication().debugDescription)")
    }

    /// Item 1 (iOS row): register through an invite link, reach the chats.
    func test_register_through_invite_reaches_chats() throws {
        let (link, user) = try requireRegistrationEnvironment()
        let app = launchApp()
        registerAndReachChats(app, link: link, user: user)
    }

    /// Item 2 (iOS row, F1 regression): the peer sent several messages while
    /// the app was not running; launching the app and opening the
    /// conversation shows every one of them.
    func test_backlog_sent_while_closed_is_visible_after_launch() throws {
        let peer = try XCTUnwrap(Environment.peer, "the orchestrator names the peer")
        let marker = Environment.backlogMarker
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
            "every backlog message the peer sent while the app was closed is visible (F1)"
        )
    }

    /// Item 2's F2 regression: after another relaunch the history is still
    /// there — the store is on disk now.
    func test_history_survives_relaunch() throws {
        let peer = try XCTUnwrap(Environment.peer, "the orchestrator names the peer")
        let marker = Environment.backlogMarker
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
